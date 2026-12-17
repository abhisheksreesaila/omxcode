"""Goal 47's robot story played the way a visitor plays it: only clicks, selects and key presses in a real page (headless
Chromium), no agent link, no upload. One visitor per process, so M5 can run N at once.

    pixi run python docs/goals/62/story.py --url http://127.0.0.1:PORT/ --out build/g62/visitor-1 [--viewport 1440x900]
        [--no-pack] [--no-video] [--server-pid PID] [--mem-file F]

Beats: start (one click on the Start screen: the fleet linked to its telemetry, clips and paper, F00118 on screen),
pivot (n by lab × outcome, chosen in the inspector), video (F00118 plays: distinct pictures a second, bytes per new
picture), question 4 (regrasps: 2,997 rows) and, when the tour was skipped, question 2 (TRI's failures by period: 2 rows),
each one click on Run (click → rows shown), pack (question 3, the three picked failures, then Export pack: it arrives as
one download), restart (another run picked, then the tour again: it opens on F00118 again). Writes results.json in --out and prints one JSON line at the end."""

import argparse
import json
import re
import sys
import time
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from harness import settle, try_settle, PROBE, OBJECTS, Net, chromium  # noqa: E402

# The full starter and the web copy's lean one (scripts/starter.py --lean) hold every run and every gripper event, so the
# answers are the same on both; --truth changes one for another starter.
TRUTH = {
    "fleet": "63,344",
    "regrasps": "2,997",
    "release_low": "6,237 of 45,622 runs",
    "release_high": "350 of 2,722 runs",
    "tri": "1,707 to 0",
    "hero": "F00118",
}

# CSS-pixel Y center of the green selection highlight drawn on a DataGrid canvas below its 30 px header, or null.
GRID_SELECTION_Y = """(sel) => {
  const wrap = document.querySelector(sel);
  const cv = wrap && wrap.querySelector('canvas');
  if (!cv || !cv.width || !cv.height) return null;
  const ctx = cv.getContext('2d');
  const d = ctx.getImageData(0, 0, cv.width, cv.height).data;
  const w = cv.width, h = cv.height;
  const rect = cv.getBoundingClientRect();
  const scaleY = rect.height / h;
  const y0 = Math.min(h - 1, Math.round(34 / scaleY));
  let sumY = 0, count = 0;
  for (let y = y0; y < h; y++) {
    for (let x = 24; x < Math.min(w, 260); x++) {
      const i = (y * w + x) * 4;
      const r = d[i], g = d[i + 1], b = d[i + 2], a = d[i + 3];
      if (a > 200 && g > 140 && g - r > 40 && g - b > 20) {
        sumY += y * scaleY;
        count++;
      }
    }
  }
  return count >= 15 ? {y: sumY / count, x: rect.left + 80, top: rect.top, height: rect.height} : null;
}"""

# Records when a Board card whose text matches re1 first shows up, and when its text first also matches re2.
WATCH = """([re1, re2]) => {
  const a = new RegExp(re1), b = new RegExp(re2); window.__watch = {appeared: null, filled: null, armed: false};
  const check = () => { if (!window.__watch.armed) return;  // (only what changes after the click counts)
    for (const o of document.querySelectorAll('[data-kind=object]')) { const t = o.textContent || '';
      if (a.test(t)) { if (window.__watch.appeared === null) window.__watch.appeared = performance.now();
                       if (b.test(t) && window.__watch.filled === null) window.__watch.filled = performance.now(); } } };
  document.addEventListener('click', () => { window.__watch.armed = true; }, {capture: true, once: true});
  new MutationObserver(check).observe(document.body, {childList: true, subtree: true, characterData: true});
}"""

# 8 s (by default) of one canvas: its pixels hashed every 15 ms (a 48x27 copy) → distinct pictures and changes a second.
SAMPLE = """async ([sel, ms]) => {
  const off = document.createElement('canvas'); off.width = 48; off.height = 27;
  const g = off.getContext('2d', {willReadFrequently: true}); let distinct = new Set(), last = '', changes = 0;
  const hash = () => { const v = document.querySelector(sel), cv = v && v.querySelector('canvas'); if (!cv || !cv.width) return '';
    g.drawImage(cv, 0, 0, 48, 27); const d = g.getImageData(0, 0, 48, 27).data; let h = 0;
    for (let i = 0; i < d.length; i += 4) h = (h * 31 + d[i] + d[i + 1] * 7 + d[i + 2] * 13) >>> 0; return String(h); };
  // (playing: from its first new picture, so the start-up after Play is its own number, startMs)
  const tc = performance.now(), first = hash();
  while (hash() === first && performance.now() - tc < 5000) await new Promise(r => setTimeout(r, 10));
  const t0 = performance.now(), startMs = +(t0 - tc).toFixed(0);
  const div0 = document.querySelector(sel), c0 = div0 && div0.mojoui ? div0.mojoui.count : 0;
  while (performance.now() - t0 < ms) {
    const v = document.querySelector(sel), cv = v && v.querySelector('canvas');
    if (cv && cv.width > 0) { g.drawImage(cv, 0, 0, 48, 27); const d = g.getImageData(0, 0, 48, 27).data; let h = 0;
      for (let i = 0; i < d.length; i += 4) h = (h * 31 + d[i] + d[i + 1] * 7 + d[i + 2] * 13) >>> 0;
      const k = String(h); if (k !== last) { changes++; last = k; } distinct.add(k); }
    await new Promise(r => setTimeout(r, 15));
  }
  const secs = (performance.now() - t0) / 1000, div1 = document.querySelector(sel);
  return {distinct: distinct.size, changes, changesPerSec: +(changes / secs).toFixed(1), secs: +secs.toFixed(2), startMs,
          drawsPerSec: +(((div1 && div1.mojoui ? div1.mojoui.count : 0) - c0) / secs).toFixed(1)};
}"""


class Visitor:
    def __init__(self, page, out, net):
        self.page, self.out, self.net = page, Path(out), net
        self.shots = self.out / "shots"
        self.shots.mkdir(parents=True, exist_ok=True)
        self.R = {"beats": {}, "timings": {}, "notes": []}
        self.page_errors = []  # (a script error in the page fails the story: round 1 lost canvas events to one unseen)
        page.on("pageerror", lambda e: self.page_errors.append(str(e)[:300]))

    def save(self):
        (self.out / "results.json").write_text(json.dumps(self.R, indent=1))

    def beat(self, name, ok, note="", shot=True):
        p = self.shots / f"{len(self.R['beats']):02d}-{re.sub('[^a-z0-9]+', '-', name.lower())}.png"
        if shot:
            try:
                self.page.screenshot(path=str(p))
            except Exception as e:
                note += f" (no screenshot: {e})"
        self.R["beats"][name] = {"ok": bool(ok), "note": str(note)[:400], "shot": str(p) if shot else ""}
        print(f"### BEAT {name}: {'OK' if ok else 'FAIL'} {str(note)[:200]}", flush=True)
        self.save()
        return ok

    def objects(self):
        return self.page.evaluate(OBJECTS)

    def wait_text(self, pattern, timeout=120):
        t0 = time.time()
        while time.time() - t0 < timeout:
            body = self.page.inner_text("body")
            if re.search(pattern, body):
                return time.time() - t0
            self.page.wait_for_timeout(200)
        return None

    # ---- the beats ----
    def start(self, timeout=180, skip_tour=False):
        page = self.page
        rail_sel = "[data-tag=story-rail], [data-name=story-rail]"
        page.locator(rail_sel).first.wait_for(timeout=30000)
        t0 = time.perf_counter()
        self.wait_text(re.escape(TRUTH["hero"]), timeout=30)
        if skip_tour:
            # Step 1 Skip tour: exercises exit_tour() when len(self.media) == 0 before running starter questions & Export pack
            page.locator("[data-tag=tour-skip], [data-name=tour-skip]").first.click()
            page.wait_for_selector(rail_sel, state="detached", timeout=15000)
            try_settle(page)
            page.locator("[data-tag=ribbon-tab-view]").first.click()
            try_settle(page)
            page.locator("button[data-kind=button]", has_text=re.compile(r"^\s*Story\s*$")).first.click()
            try_settle(page)
            took = time.perf_counter() - t0
            objs = self.objects()
            self.R["timings"]["start_s"] = round(took, 2)
            self.R["start_objects"] = objs
            body = page.inner_text("body")
            hero = [o for o in objs if o.startswith("video") and TRUTH["hero"] in o]
            ok = bool(hero) and TRUTH["fleet"] in body
            return self.beat("start", ok, f"{took:.1f} s (skipped on Step 1 -> story_hero); {len(objs)} cards: " + "; ".join(o[:60] for o in objs))

        def check_no_clip(label):
            res = page.evaluate("""() => {
              const bs = document.querySelector('.board-scroll');
              if (!bs) return { ok: false, reason: 'no .board-scroll' };
              const bsr = bs.getBoundingClientRect();
              const desktop = window.innerWidth >= 720;
              const clipped = [];
              for (const el of document.querySelectorAll('.board > .object')) {
                const tag = el.dataset.tag || '';
                if (tag === 'board-guide' || el.dataset.tone === '1') continue;
                const r = el.getBoundingClientRect();
                if (r.width === 0 || r.height === 0) continue;
                if (r.left < bsr.left - 0.5) clipped.push({ tag, edge: 'left', delta: Math.round(r.left - bsr.left) });
                const rightLimit = desktop ? (bsr.right - 15) : (bsr.right + 1);
                if (r.right > rightLimit) clipped.push({ tag, edge: 'right', delta: Math.round(r.right - rightLimit) });
              }
              const hScroll = bs.scrollWidth > bs.clientWidth + 1;
              return { ok: clipped.length === 0 && !hScroll, clipped, hScroll, cw: bs.clientWidth, sw: bs.scrollWidth };
            }""")
            return {"step": label, **res}

        # Step 1: opens directly on single failed run F00118 (video 0:16 + 244 time-linked sensor rows)
        assert self.wait_text(r"(?i)step 1 of 4", timeout=15) is not None, "Step 1 eyebrow did not appear"
        assert self.wait_text(r"\b244 rows\b", timeout=30) is not None, "Step 1 244 rows did not appear"
        assert self.wait_text(r"/ 0:16\b", timeout=30) is not None, "Step 1 video duration 0:16 did not appear"
        try_settle(page)
        clip_checks = [check_no_clip("step1")]

        # Step 1 -> Step 2: one click stops the clip where the gripper opens (13.53 s, row 204), paused; the rows drive it:
        # +6 rows (13.93 s) still reads 0:13, one more (14.0 s) reads 0:14
        page.locator("[data-tag=tour-next], [data-name=tour-next]").first.click()
        assert self.wait_text(r"(?i)step 2 of 4", timeout=15) is not None, "Step 1 -> Step 2 single click failed"
        assert self.wait_text(r"0:13 / 0:16", timeout=15) is not None, "Step 2 did not seek to 0:13 / 0:16"
        vcard = page.locator("[data-kind=object][data-tag^=video], [data-kind=object][data-name^=video]").first
        has_play_btn = vcard.locator("button", has_text=re.compile(r"^\s*play\s*$", re.I)).count() > 0
        has_pause_btn = vcard.locator("button", has_text=re.compile(r"^\s*pause\s*$", re.I)).count() > 0
        page.wait_for_timeout(1100)  # a playing video at 13.535 s reaches 14.0 s in 465 ms; paused must still read 0:13 / 0:16
        step2_paused_hold = has_play_btn and (not has_pause_btn) and ("0:13 / 0:16" in vcard.inner_text())
        clip_checks.append(check_no_clip("step2"))

        sel_info = None
        t_sel = time.time()
        while time.time() - t_sel < 10:
            cand = page.evaluate("s => (" + GRID_SELECTION_Y + ")(s)", "[data-tag=tablecard0]") or page.evaluate(
                "s => (" + GRID_SELECTION_Y + ")(s)", "[data-name=tablecard0]"
            )
            if cand and cand["y"] >= 52:  # the highlighted row, below the 26 px header
                sel_info = cand
                break
            page.wait_for_timeout(150)
        step2_row210_stays_013 = False
        step2_row211_seeks_014 = False
        if sel_info:
            page.locator("[data-tag=tablecard0], [data-name=tablecard0]").first.scroll_into_view_if_needed()  # (a phone: below the step card)
            sel_info = page.evaluate("s => (" + GRID_SELECTION_Y + ")(s)", "[data-tag=tablecard0]") or sel_info
            page.mouse.click(sel_info["x"], sel_info["top"] + sel_info["y"])
            try_settle(page)
            for _ in range(6):
                page.keyboard.press("ArrowDown")
                try_settle(page)
            page.wait_for_timeout(250)
            step2_row210_stays_013 = "0:13 / 0:16" in vcard.inner_text()
            page.keyboard.press("ArrowDown")
            step2_row211_seeks_014 = self.wait_text(r"0:14 / 0:16", timeout=10) is not None
            page.wait_for_function(
                """() => {
                  const v = document.querySelector('[data-kind=canvas][data-tag=video]');
                  const m = v && document.getElementById('n' + v.dataset.node + '-meta');
                  return !!(m && m.dataset.frames === '0');
                }""",
                timeout=10000,
            )
            try_settle(page)
        step2_ok = step2_paused_hold and step2_row210_stays_013 and step2_row211_seeks_014

        # Step 2 -> Step 3: every run, two queries; the callout's figures are the answers' own numbers
        callout = page.locator("[data-tag=tour-callout], [data-name=tour-callout]").first
        page.locator("[data-tag=tour-next], [data-name=tour-next]").first.click()
        assert self.wait_text(r"(?i)step 3 of 4", timeout=15) is not None, "Step 2 -> Step 3 single click failed"
        page.wait_for_function(
            "() => ['release_height', 'tri_failures'].every(n => [...document.querySelectorAll('[data-kind=object][data-tag^=tablecard]')].some(o => o.textContent.includes(n) && o.textContent.includes('2 rows')))",
            timeout=30000,
        )
        try_settle(page)
        clip_checks.append(check_no_clip("step3"))
        step3_text = callout.inner_text()
        step3_ok = all(TRUTH[k] in step3_text for k in ("release_low", "release_high", "tri"))

        # Step 3 -> Step 4: the run again beside the controls an agent calls, and the link to its replay
        page.locator("[data-tag=tour-next], [data-name=tour-next]").first.click()
        assert self.wait_text(r"(?i)step 4 of 4", timeout=15) is not None, "Step 3 -> Step 4 single click failed"
        assert self.wait_text(r"0:13 / 0:16", timeout=15) is not None, "Step 4 did not stop the clip at 0:13 / 0:16"
        try_settle(page)
        clip_checks.append(check_no_clip("step4"))
        all_unclipped = all(c["ok"] for c in clip_checks)
        step4_text = callout.inner_text()
        link = page.locator("[data-tag=tour-link], [data-name=tour-link]").count()
        step4_ok = all(w in step4_text for w in ("seek", "run-query", "link")) and link == 1
        self.R["tour_checks"] = {
            "single_clicks_to_last_step": 3,
            "step2_selection": sel_info,
            "step2_paused_hold": step2_paused_hold,
            "step2_row210_stays_013": step2_row210_stays_013,
            "step2_row211_seeks_014": step2_row211_seeks_014,
            "clip_checks": clip_checks,
            "all_unclipped": all_unclipped,
            "step3_text": step3_text[:400],
            "step3_ok": step3_ok,
            "step4_text": step4_text[:400],
            "step4_ok": step4_ok,
        }

        # Explore freely -> open View -> Story inspector for follow-up questions
        try_settle(page)
        page.locator("[data-tag=tour-explore], [data-name=tour-explore]").first.click()
        page.wait_for_selector(rail_sel, state="detached", timeout=15000)
        try_settle(page)
        page.locator("[data-tag=ribbon-tab-view]").first.click()
        try_settle(page)
        page.locator("button[data-kind=button]", has_text=re.compile(r"^\s*Story\s*$")).first.click()
        try_settle(page)
        took = time.perf_counter() - t0
        objs = self.objects()
        self.R["timings"]["start_s"] = round(took, 2)
        self.R["start_objects"] = objs
        hero = [o for o in objs if o.startswith("video") and TRUTH["hero"] in o]
        slices = [o for o in objs if "episode_telemetry" in o and "244 rows" in o]
        ok = (
            bool(hero)
            and bool(slices)
            and bool(sel_info)
            and step2_ok
            and step3_ok
            and step4_ok
            and all_unclipped
            and TRUTH["fleet"] in page.inner_text("body")
        )
        return self.beat(
            "start",
            ok,
            f"{took:.1f} s (4-step tour, step2={step2_ok}, step3={step3_ok}, step4={step4_ok}, unclipped={all_unclipped}); {len(objs)} cards: "
            + "; ".join(o[:60] for o in objs),
        )

    def pivot(self):
        page = self.page
        page.locator("[data-tag=ribbon-tab-insert]").first.click()  # (goal 76: Pivot lives on the ribbon's Insert tab, D-7624)
        try_settle(page)
        page.locator("button[data-kind=button]", has_text=re.compile(r"^\s*Pivot\s*$")).first.click()
        try_settle(page)
        # (goal 76: an inserted card opens no panel; a visitor taps the new pivot's title for its settings, D-7624)
        page.locator("[data-tag^=pivot] button[data-kind=button]").filter(has_not_text=re.compile(r"^\s*(close|×|✕)?\s*$", re.I)).first.click()
        try_settle(page)
        runs = []
        for label, option in (("Value", "n"), ("Rows", "lab"), ("Columns", "outcome")):
            sel = f'select[aria-label="{label}"]'
            page.wait_for_selector(sel, timeout=20000)
            w0 = time.perf_counter()
            page.select_option(sel, label=option)
            try_settle(page)
            runs.append({"choice": f"{label}={option}", "wallMs": round((time.perf_counter() - w0) * 1000)})
        self.R["timings"]["pivot"] = runs
        piv = [o for o in self.objects() if o.startswith("pivot")]
        ok = bool(piv) and "lab" in piv[0] and "outcome" in piv[0] and "AUTOLab" in piv[0]
        return self.beat("pivot by lab", ok, piv[0] if piv else "no pivot card")

    def video(self, seconds=6.0):
        page = self.page
        vsel = "[data-kind=canvas][data-tag=video]"
        page.wait_for_selector(vsel, timeout=30000)
        card = page.locator("[data-kind=object][data-tag^=video]").first
        # (the story's opening plays the clip once, as following a row does: from the start again, as a person would:
        # pause it if it plays, tap the start of the seek bar, then Play)
        pause = card.locator("button", has_text=re.compile(r"^\s*pause\s*$", re.I))
        if pause.count():
            pause.first.click()
            try_settle(page)
        seek = card.locator("[data-kind=canvas][data-tag=seek]").first
        if seek.count():
            box = seek.bounding_box()
            page.mouse.click(box["x"] + 1, box["y"] + box["height"] / 2)
            try_settle(page)
        btn = card.locator("button", has_text=re.compile(r"^\s*play\s*$", re.I)).first
        t_click = time.perf_counter()
        btn.click()
        t0 = time.perf_counter()
        n0 = len(self.net.events)
        node0 = page.get_attribute(vsel, "data-node")
        fs0 = page.evaluate("() => JSON.parse(JSON.stringify(window.mojouiFrameStats || {}))")
        sample = page.evaluate(SAMPLE, [vsel, int(seconds * 1000)])
        fs1 = page.evaluate("() => JSON.parse(JSON.stringify(window.mojouiFrameStats || {}))")
        frames = [e for e in self.net.events[n0:] if e[1] == "response" and "/frame/" in e[2]]
        node = page.get_attribute(vsel, "data-node")
        vframes = [e for e in frames if f"/frame/" in e[2] and f"/{node}?" in e[2]]
        vbytes = sum(e[3] for e in vframes)  # (every answer for the video canvas: pictures, and "same" answers' headers)
        pictures = [e for e in vframes if e[4] == 200]
        per = (sum(e[3] for e in pictures) / len(pictures)) if pictures else 0
        # pushed pictures (one /push stream carries every playing canvas's): the page counts each canvas's share (framing
        # included); a stream's own HTTP bytes, when it ended inside the window, are shared out by those shares
        d = lambda k: {f: fs1.get(k, {}).get(f, 0) - fs0.get(k, {}).get(f, 0) for f in ("answers", "bytes", "pictures", "pictureBytes")}
        mine, every = d(node0), {f: sum(d(k)[f] for k in fs1) for f in ("answers", "bytes", "pictures", "pictureBytes")}
        batches = [e for e in self.net.events[n0:] if e[1] == "response" and "/push/" in e[2]]  # (a push stream's own HTTP bytes, when it ended in the window)
        if mine["answers"]:
            overhead = max(0, sum(e[3] for e in batches) - every["bytes"])
            vbytes += mine["bytes"] + overhead * (mine["bytes"] / every["bytes"] if every["bytes"] else 0)
            per = mine["pictureBytes"] / mine["pictures"] if mine["pictures"] else per
            pictures = pictures + [None] * mine["pictures"]
            vframes = vframes + [None] * mine["answers"]
        new_bytes = per * sample["distinct"]  # (each distinct picture shown once, at the average size of one picture)
        ratio = (vbytes / new_bytes) if new_bytes else None
        sample.update({"frameAnswers": len(vframes), "pictureAnswers": len(pictures), "videoBytes": vbytes, "allFrameBytes": sum(e[3] for e in frames),
                       "bytesPerNewPictureRatio": round(ratio, 2) if ratio else None, "secsSinceClick": round(t0 - t_click, 2)})
        self.R["timings"]["video"] = sample
        try:
            card.locator("button", has_text=re.compile(r"^\s*pause\s*$", re.I)).first.click(timeout=3000)
        except Exception:
            pass
        try_settle(page)
        ok = sample["changesPerSec"] >= 12
        return self.beat("F00118 plays", ok, f"{sample['changesPerSec']} pictures/s ({sample['distinct']} distinct in {sample['secs']} s), "
                         f"{len(vframes)} frame answers, {vbytes / 1024:.0f} KB, {sample['bytesPerNewPictureRatio']}× the new pictures' bytes")

    def question(self, k, name, rows_re, expect):
        page = self.page
        if not page.locator("[data-tag=questions]").count():  # (the inspector turned to a pivot: back to the story, as a visitor would)
            page.locator("[data-tag=ribbon-tab-view]").first.click()  # (goal 76: Story lives on the ribbon's View tab, D-7624)
            try_settle(page)
            page.locator("button[data-kind=button]", has_text=re.compile(r"^\s*Story\s*$")).first.click()
            try_settle(page)
        run = page.locator(f"[data-tag=questions] button[data-tag=run-question-{k}]").first
        run.wait_for(timeout=30000)
        named = rf"(?<![a-z_]){name}(?![a-z_])"  # (a card's text can run on, "regrasped2,997 rows": no word boundary there)
        page.evaluate(WATCH, [named, rows_re])
        w0 = time.perf_counter()
        run.click()
        page.wait_for_function("() => window.__watch.filled !== null", timeout=300000)
        wall = time.perf_counter() - w0
        w = page.evaluate("() => window.__watch")
        t0c = page.evaluate("() => window.__probe.clicks[window.__probe.clicks.length - 1]")  # (the click itself, in the page)
        try_settle(page)
        ms = round(w["filled"] - t0c, 1)
        t = {"clickToRowsMs": ms, "cardAppearedMs": round(w["appeared"] - t0c, 1) if w["appeared"] else None, "wallMs": round(wall * 1000)}
        self.R["timings"][f"question{k}"] = t
        card = [o for o in self.objects() if re.search(named, o)]
        ok = bool(card) and expect in card[-1]
        return self.beat(f"question {k}: {name}", ok, f"click → rows {ms} ms; {card[-1] if card else 'no card'}")

    def into_view(self, loc):
        """Scrolled to and still there once the page is quiet: over a real network the screen a click asked for can land
        during the scroll (the element swapped, the board back where it was), and a click would go below the window."""
        page = self.page
        for _ in range(5):
            try:
                loc.scroll_into_view_if_needed(timeout=5000)
                try_settle(page)
                box = loc.bounding_box()
                if box and box["y"] >= 0 and box["y"] + 100 <= page.viewport_size["height"]:
                    return box
            except Exception as e:
                if "not attached" not in str(e) and "Timeout" not in str(e):
                    raise
        raise RuntimeError("still not on screen after five scrolls")

    def restart(self, card=""):
        """Another filmed run picked (in the fleet table, or in answer card `card`, its third row), then Restart guided
        tour: step 1 shows F00118's video again."""
        page = self.page
        name = "restart after another run" + (f" (in {card})" if card else "")
        fleet = "[data-kind=object][data-tag=table], [data-kind=object][data-name=table]"
        self.into_view(page.locator(fleet).first)
        if card:
            grid = page.locator("[data-tag^=tablecard]:has(button[data-tag=export-pack])", has_text=re.compile(rf"(?<![a-z_]){card}(?![a-z_])")).last.locator("canvas").first
            box = self.into_view(grid)
            page.mouse.click(box["x"] + 100, box["y"] + 30 + 26 * 2.5)
        else:
            sel = page.evaluate("s => (" + GRID_SELECTION_Y + ")(s)", fleet)
            if not sel:
                return self.beat(name, False, "the fleet table shows no picked row")
            page.mouse.click(sel["x"], sel["top"] + sel["y"] + 26)  # (the next row: F00124, filmed too)
        other = self.wait_text(r"F00124\.mp4", timeout=15) is not None
        if card:  # (the fleet's own row, still the one picked there, clicked again: its clip comes back; then the card's once more)
            self.into_view(page.locator(fleet).first)
            sel = page.evaluate("s => (" + GRID_SELECTION_Y + ")(s)", fleet)
            if sel:
                page.mouse.click(sel["x"], sel["top"] + sel["y"])
            if not sel or self.wait_text(r"F00118\.mp4", timeout=10) is None:
                return self.beat(name, False, f"F00118 clicked again in the fleet table doesn't bring its clip back (row shown: {bool(sel)})")
            box = self.into_view(grid)
            page.mouse.click(box["x"] + 100, box["y"] + 30 + 26 * 2.5)
            other = other and self.wait_text(r"F00124\.mp4", timeout=15) is not None
        page.locator("[data-tag=ribbon-tab-view]").first.click()
        try_settle(page)
        again = page.locator("button[data-kind=button]", has_text=re.compile(r"Restart guided tour"))
        if not again.count():
            page.locator("button[data-kind=button]", has_text=re.compile(r"^\s*Story\s*$")).first.click()
            try_settle(page)
        again.first.click()
        step1 = self.wait_text(r"(?i)step 1 of 4", timeout=15) is not None
        hero = self.wait_text(r"F00118\.mp4", timeout=15) is not None
        try_settle(page)
        cards = [o for o in self.objects() if o.startswith("video")]
        return self.beat(name, other and step1 and hero and len(cards) == 1, f"picked F00124: {other}; step 1: {step1}; " + "; ".join(c[:60] for c in cards))

    def sql_shown(self):
        text = " ".join(self.page.locator("[data-tag=questions]").all_inner_texts())
        ok = "SELECT" in text and "JOIN LINKED" in text and "failures where the gripper" in text
        self.R["questions_text"] = text[:2000]
        return self.beat("questions in words with their SQL", ok, text[:200], shot=False)

    def pack(self, name="picked"):
        page = self.page
        card = page.locator("[data-tag^=tablecard]:has(button[data-tag=export-pack])", has_text=re.compile(rf"(?<![a-z_]){name}(?![a-z_])")).last
        btn = card.locator("button[data-tag=export-pack]").first
        with page.expect_download(timeout=300000) as dl:
            btn.click()
        d = dl.value
        path = self.out / (d.suggested_filename or "pack.zip")
        d.save_as(str(path))
        names = []
        try:
            with zipfile.ZipFile(path) as z:
                names = z.namelist()
        except zipfile.BadZipFile:
            pass
        try_settle(page)
        self.R["pack"] = {"file": path.name, "bytes": path.stat().st_size, "entries": names[:40]}
        pdfs = [n for n in names if n.endswith(".pdf")]
        clips = [n for n in names if n.endswith(".mp4")]
        return self.beat("Export pack downloads", bool(pdfs) and bool(clips), f"{path.name}: {len(pdfs)} PDFs, {len(clips)} clips, {path.stat().st_size // 1024} KB")


def play(page, out, net, pack=True, video=True, skip_tour=False, tour_only=False):
    v = Visitor(page, out, net)
    try:
        if not v.start(skip_tour=skip_tour):
            return v.R
        v.sql_shown()
        if tour_only:
            v.beat("no script errors in the page", not v.page_errors, "; ".join(v.page_errors[:3]) or "none", shot=False)
            return v.R
        v.pivot()
        if video:
            v.video()
        if skip_tour:  # (the tour's step 3 has put this card up already: its Run couldn't be told from the card there)
            v.question(2, "tri_failures", r"(?<![\d,])2 rows", "2 rows")
        v.question(4, "regrasped", re.escape(TRUTH["regrasps"]), TRUTH["regrasps"])
        if pack:
            v.question(3, "picked", r"(?<![\d,])3 rows", "3 rows")
            v.pack("picked")
            v.restart("picked")
            page.locator("[data-tag=tour-skip], [data-name=tour-skip]").first.click()
            try_settle(page)
        v.restart()
    except Exception as e:
        v.beat("crashed", False, repr(e)[:400])
    v.beat("no script errors in the page", not v.page_errors, "; ".join(v.page_errors[:3]) or "none", shot=False)
    return v.R


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--viewport", default="1440x900")
    ap.add_argument("--no-pack", action="store_true")
    ap.add_argument("--no-video", action="store_true")
    ap.add_argument("--skip-tour", action="store_true", help="click Skip tour on Step 1 before running questions and Export pack")
    ap.add_argument("--tour-only", action="store_true", help="verify the 4-step Guided Story Tour + Story SQL without desktop ribbon beats (for <700px phone viewports)")
    ap.add_argument(
        "--truth",
        default="",
        help="key=value pairs separated by ';', for another starter's answers (see TRUTH)",
    )
    ap.add_argument("--hold", type=float, default=0, help="seconds to keep the tab open after the story (at rest)")
    args = ap.parse_args()
    if args.truth:
        TRUTH.update(kv.split("=", 1) for kv in args.truth.split(";") if kv)
    w, h = map(int, args.viewport.split("x"))
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    from playwright.sync_api import sync_playwright
    with sync_playwright() as p:
        b = chromium(p)
        ctx = b.new_context(viewport={"width": w, "height": h}, accept_downloads=True)
        page = ctx.new_page()
        page.add_init_script(PROBE)
        errors = []
        page.on("pageerror", lambda e: errors.append("pageerror: " + str(e)[:300]))
        page.on("console", lambda m: errors.append(f"console {m.type}: {m.text[:300]}") if m.type == "error" else None)
        net = Net(page)
        t0 = time.perf_counter()
        page.goto(args.url, wait_until="load")
        if page.locator("#mojoui-notice[open]").count():  # (a hosted copy's note first, MOJOUI_NOTICE: a visitor reads it and goes on)
            R0 = page.locator("#mojoui-notice h2").inner_text()
            print(f"### NOTICE: {R0}", flush=True)
            page.click("#mojoui-notice .mojoui-notice-go")
            page.wait_for_selector("#mojoui-notice", state="detached", timeout=5000)
        settle(page)
        R = play(page, out, net, pack=not args.no_pack, video=not args.no_video, skip_tour=args.skip_tour, tour_only=args.tour_only)
        R["first_load_s"] = round(time.perf_counter() - t0, 2)
        R["errors"] = errors[:20]
        R["ok"] = all(b_["ok"] for b_ in R["beats"].values()) and bool(R["beats"])
        if args.hold:
            time.sleep(args.hold)
        (out / "results.json").write_text(json.dumps(R, indent=1))
        print("RESULT " + json.dumps({"ok": R["ok"], "beats": {k: v["ok"] for k, v in R["beats"].items()}, "timings": R["timings"]}), flush=True)
        try:
            sid = page.evaluate("() => { const r = document.getElementById('mojoui-root'); return r && r.dataset.sid || ''; }")
            if sid:
                page.evaluate("async sid => { await fetch('/bye/' + sid, {method: 'POST'}); }", sid)
        except Exception:
            pass
        b.close()
    return R["ok"]


if __name__ == "__main__":
    sys.exit(0 if main() else 1)  # (round 3: a failed beat exits 1, so a script's `|| warn` hears it)

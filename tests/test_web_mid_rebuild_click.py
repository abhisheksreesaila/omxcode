"""Verify tagged Button clicks survive a background rebuild (e.g. ffprobe) without dropping,
while genuine double-clicks, file controls, ambiguous buttons, stale versions, ignored events,
hidden buttons, and modal alerts are handled safely."""
import html as html_lib
import json
import os
import re
import sys
import tempfile
import threading
from pathlib import Path
from starlette.testclient import TestClient

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "mojoui/hosts"))
import web  # noqa: E402


def _node(kind, text="", name="", msg=0, msg2=0, hidden=False, options=None, children=None):
    return {
        "a11y_name": "",
        "align_items": 0,
        "children": children if children is not None else [],
        "fills": False,
        "grows": False,
        "h": 0,
        "height_from_parent": False,
        "hidden": hidden,
        "hint": "",
        "justify_items": 0,
        "kind": kind,
        "max_w": 0,
        "min_w": 0,
        "msg": msg,
        "msg2": msg2,
        "name": name,
        "options": options if options is not None else [],
        "pad_h": 0,
        "pad_v": 0,
        "size": 0,
        "spacing": 0,
        "style": 0,
        "text": text,
        "tip": "",
        "value": 0,
        "w": 0,
        "width_from_parent": False,
        "x": 0,
        "y": 0,
    }


class FakeMod:
    """Minimal web-host module exercising web.py's real wake_fd + jobs() background rebuild path."""

    def __init__(self):
        self.clicks = 0
        self.step = 1
        self.shifted = False
        self.btn_text = "Next step"
        self.btn_hidden = False
        self.show_alert = False
        self.dup_btn = False
        self.show_picker = False
        self.ignore_next = False
        self.rfd, self.wfd = os.pipe()
        self.jobs_ran = threading.Event()

    def new_session(self):
        return 1

    def close(self, h):
        pass

    def title(self, h):
        return "mid-rebuild test"

    def theme_key(self, h):
        return "omxqua-dark"

    def resize(self, h, w, ht):
        return json.dumps({"rebuild": False, "patches": []})

    def theme(self, h):
        return "omxqua\x1fdark\x1f:root{}\x1f\x1f{}"

    def view(self, h):
        kids = []
        nodes = [_node(web.VSTACK, children=kids)]
        if self.shifted:
            kids.append(len(nodes))
            nodes.append(_node(web.TEXT, text="Video probed 0:16"))
        kids.append(len(nodes))
        nodes.append(_node(web.TEXT, text=f"STEP {self.step} OF 4"))
        kids.append(len(nodes))
        nodes.append(_node(web.BUTTON, text=self.btn_text, name="tour-next", msg=42, hidden=self.btn_hidden))
        if self.dup_btn:
            kids.append(len(nodes))
            nodes.append(_node(web.BUTTON, text=self.btn_text, name="tour-next", msg=42, hidden=False))
        if self.show_picker:
            kids.append(len(nodes))
            nodes.append(_node(web.BUTTON, text="Open CSV", name="pick-csv", msg=50, msg2=51, options=[".csv"]))
        if self.show_alert:
            kids.append(len(nodes))
            nodes.append(_node(web.ALERT, text="Modal warning"))
        return json.dumps(nodes)

    def wake_fd(self):
        return self.rfd

    def jobs(self, h):
        self.jobs_ran.set()
        return json.dumps({"rebuild": True})

    def trigger_bg_rebuild(self, client, sid):
        self.jobs_ran.clear()
        os.write(self.wfd, b"x")
        assert self.jobs_ran.wait(timeout=5.0), "jobs_ended thread did not run"
        # /wait returns "1" only after jobs_ended updates s.pending and s.nodes under s.lock
        w = client.get(f"/wait/{sid}")
        assert w.status_code == 200 and w.text == "1", f"/wait did not observe pending rebuild: {w.status_code} {w.text!r}"

    def event(self, h, n, second, text, number):
        nodes = json.loads(self.view(h))
        if not 0 <= n < len(nodes) or nodes[n]["kind"] != web.BUTTON or nodes[n]["hidden"]:
            return json.dumps({"ignored": True})
        if self.ignore_next:
            self.ignore_next = False
            return json.dumps({"ignored": True})
        self.clicks += 1
        self.step += 1
        self.btn_text = f"Next step {self.step}"
        return json.dumps({"rebuild": True})


def _extract_v(page_html):
    m = re.search(r'id="mojoui-v"[^>]*value="(\d+)"|value="(\d+)"[^>]*id="mojoui-v"', page_html)
    assert m, f"mojoui-v not found in HTML: {page_html[:600]}"
    return int(m.group(1) or m.group(2))


def _extract_sid_v_n(page_html, tag="tour-next"):
    sid = re.search(r'data-sid="([^"]+)"', page_html).group(1)
    v = _extract_v(page_html)
    m = re.search(rf'<(?:button|label)\b[^>]*data-tag="{re.escape(tag)}"[^>]*>', page_html)
    assert m, f'{tag} control not found in HTML: {page_html[:1200]}'
    tag_html = m.group(0)
    vals_m = re.search(r'hx-vals="([^"]+)"|hx-vals=\'([^\']+)\'', tag_html)
    if not vals_m:
        # FilePicker puts hx-vals on its nested <input type="file">
        after = page_html[m.end():m.end() + 600]
        vals_m = re.search(r'hx-vals="([^"]+)"|hx-vals=\'([^\']+)\'', after)
    assert vals_m, f"hx-vals missing on {tag}: {tag_html}"
    vals = json.loads(html_lib.unescape(vals_m.group(1) or vals_m.group(2)))
    return sid, v, int(vals["n"])


def main():
    web.PUBLIC = True
    web.MAX_SESSIONS, web.NEW_PER_S, web.IP_PER_S, web.PER_IP = 12, 1000.0, 1000.0, 6
    mod = FakeMod()
    sys.modules["mojoui_app"] = mod
    try:
        with tempfile.TemporaryDirectory() as td:
            app = web.make_app(td)
            with TestClient(app) as client:
                r = client.get("/?boot=1", headers={"X-Real-IP": "10.9.0.1"})
                assert r.status_code == 200
                sid, v0, n0 = _extract_sid_v_n(r.text)
                assert n0 == 2 and "STEP 1 OF 4" in r.text

                # Case 1: Pending background rebuild (ffprobe) shifts button 2 -> 3 -> click lands cleanly
                mod.shifted = True
                mod.trigger_bg_rebuild(client, sid)
                r1 = client.post(f"/e/{sid}", data={"n": str(n0), "v": str(v0)})
                assert r1.status_code == 200
                assert mod.clicks == 1 and mod.step == 2, f"Case 1 failed: clicks={mod.clicks}, step={mod.step}"
                assert "STEP 2 OF 4" in r1.text

                # Case 2: Genuine double-click with stale v0=0 MUST stay ignored
                r_dup = client.post(f"/e/{sid}", data={"n": str(n0), "v": str(v0)})
                assert r_dup.status_code == 200 and r_dup.text == ""
                assert mod.clicks == 1 and mod.step == 2, f"Case 2 failed: clicks={mod.clicks}"

                # Case 3: Background rebuild ALREADY flushed by /pending -> s.bg_rebuild_from == v1
                _, v1, n1 = _extract_sid_v_n(r1.text)
                mod.shifted = False  # shifts button 3 -> 2
                mod.trigger_bg_rebuild(client, sid)
                r_pend = client.post(f"/pending/{sid}", data={"v": str(v1)})
                assert r_pend.status_code == 200 and _extract_v(r_pend.text) == v1 + 1
                r2 = client.post(f"/e/{sid}", data={"n": str(n1), "v": str(v1)})
                assert r2.status_code == 200
                assert mod.clicks == 2 and mod.step == 3, f"Case 3 failed: clicks={mod.clicks}, step={mod.step}"
                assert "STEP 3 OF 4" in r2.text

                # Case 3b: A second click with the same stale v1 MUST be ignored (bg_rebuild_from cleared)
                r2_dup = client.post(f"/e/{sid}", data={"n": str(n1), "v": str(v1)})
                assert r2_dup.status_code == 200 and r2_dup.text == ""
                assert mod.clicks == 2 and mod.step == 3

                # Case 4: Background rebuild changed button text -> MUST NOT replay, MUST return refreshed screen
                _, v2, n2 = _extract_sid_v_n(r2.text)
                mod.shifted = True
                mod.btn_text = "Different action now"
                mod.trigger_bg_rebuild(client, sid)
                r3 = client.post(f"/e/{sid}", data={"n": str(n2), "v": str(v2)})
                assert r3.status_code == 200
                assert mod.clicks == 2 and mod.step == 3
                assert "Different action now" in r3.text and _extract_v(r3.text) == v2 + 1

                # Case 5: Background rebuild hid the button -> MUST NOT replay, MUST return refreshed screen
                _, v3, n3 = _extract_sid_v_n(r3.text)
                mod.shifted = False
                mod.btn_hidden = True
                mod.trigger_bg_rebuild(client, sid)
                r4 = client.post(f"/e/{sid}", data={"n": str(n3), "v": str(v3)})
                assert r4.status_code == 200
                assert mod.clicks == 2 and mod.step == 3
                assert "hidden" in r4.text and _extract_v(r4.text) == v3 + 1

                # Case 6: Background rebuild opened a modal ALERT -> MUST NOT replay, MUST return alert overlay
                mod.btn_hidden = False
                mod.trigger_bg_rebuild(client, sid)
                r_unhide = client.post(f"/pending/{sid}")
                _, v4, n4 = _extract_sid_v_n(r_unhide.text)
                mod.shifted = True
                mod.show_alert = True
                mod.trigger_bg_rebuild(client, sid)
                r5 = client.post(f"/e/{sid}", data={"n": str(n4), "v": str(v4)})
                assert r5.status_code == 200
                assert mod.clicks == 2 and mod.step == 3
                assert "Modal warning" in r5.text and _extract_v(r5.text) == v4 + 1
                mod.show_alert = False
                mod.trigger_bg_rebuild(client, sid)
                r_clear = client.post(f"/pending/{sid}")
                _, v5, n5 = _extract_sid_v_n(r_clear.text)

                # Case 7: second != 0 on a tagged button during background rebuild -> MUST NOT replay
                mod.shifted = False
                mod.trigger_bg_rebuild(client, sid)
                r6 = client.post(f"/e/{sid}", data={"n": str(n5), "v": str(v5), "second": "1"})
                assert r6.status_code == 200
                assert mod.clicks == 2 and mod.step == 3
                assert _extract_v(r6.text) == v5 + 1

                # Case 8: FilePicker (msg2 != 0) during background rebuild -> MUST NOT replay
                mod.show_picker = True
                mod.trigger_bg_rebuild(client, sid)
                r_pk = client.post(f"/pending/{sid}")
                _, v6, n_pk = _extract_sid_v_n(r_pk.text, tag="pick-csv")
                mod.shifted = True
                mod.trigger_bg_rebuild(client, sid)
                r7 = client.post(f"/e/{sid}", data={"n": str(n_pk), "v": str(v6)})
                assert r7.status_code == 200
                assert mod.clicks == 2 and mod.step == 3
                assert _extract_v(r7.text) == v6 + 1
                mod.show_picker = False
                mod.trigger_bg_rebuild(client, sid)
                r_npk = client.post(f"/pending/{sid}")
                _, v7, n7 = _extract_sid_v_n(r_npk.text)

                # Case 9: Duplicate identical tagged buttons -> uniqueness check MUST reject
                mod.dup_btn = True
                mod.shifted = False
                mod.trigger_bg_rebuild(client, sid)
                r8 = client.post(f"/e/{sid}", data={"n": str(n7), "v": str(v7)})
                assert r8.status_code == 200
                assert mod.clicks == 2 and mod.step == 3
                assert _extract_v(r8.text) == v7 + 1
                mod.dup_btn = False
                mod.trigger_bg_rebuild(client, sid)
                r_ndup = client.post(f"/pending/{sid}")
                _, v8, n8 = _extract_sid_v_n(r_ndup.text)

                # Case 10: Stale v (from before a user rebuild, not in bg_snaps) in pending branch -> MUST NOT replay, MUST flush pending rebuild
                mod.shifted = True
                mod.trigger_bg_rebuild(client, sid)
                r9 = client.post(f"/e/{sid}", data={"n": str(n8), "v": str(v0)})
                assert r9.status_code == 200
                assert mod.clicks == 2 and mod.step == 3
                assert _extract_v(r9.text) == v8 + 1

                # Case 11a: d.ignored on pending rebuild -> flushes pending rebuild to browser
                _, v9, n9 = _extract_sid_v_n(r9.text)
                mod.shifted = False
                mod.ignore_next = True
                mod.trigger_bg_rebuild(client, sid)
                r10 = client.post(f"/e/{sid}", data={"n": str(n9), "v": str(v9)})
                assert r10.status_code == 200
                assert mod.clicks == 2 and mod.step == 3
                assert _extract_v(r10.text) == v9 + 1

                # Case 11b: d.ignored on flushed bg rebuild -> consumes bg_rebuild_from (second stale click MUST NOT fire)
                _, v10, n10 = _extract_sid_v_n(r10.text)
                mod.shifted = True
                mod.trigger_bg_rebuild(client, sid)
                r_p10 = client.post(f"/pending/{sid}", data={"v": str(v10)})
                assert _extract_v(r_p10.text) == v10 + 1
                mod.ignore_next = True
                r11a = client.post(f"/e/{sid}", data={"n": str(n10), "v": str(v10)})
                assert r11a.status_code == 200 and r11a.text == ""
                assert mod.clicks == 2 and mod.step == 3
                # Now mod.ignore_next is False: replaying the same stale v10 MUST stay ignored because bg_rebuild_from was cleared
                r11b = client.post(f"/e/{sid}", data={"n": str(n10), "v": str(v10)})
                assert r11b.status_code == 200 and r11b.text == ""
                assert mod.clicks == 2 and mod.step == 3, f"Case 11b replayed stale v after ignored click: clicks={mod.clicks}"

                # Case 12: User rebuild between a flushed background rebuild and a stale click clears bg_rebuild_from
                _, v11, n11 = _extract_sid_v_n(r_p10.text)
                mod.shifted = False
                mod.trigger_bg_rebuild(client, sid)
                r_p11 = client.post(f"/pending/{sid}", data={"v": str(v11)})
                _, v12, n12 = _extract_sid_v_n(r_p11.text)
                # User performs a normal click on the new screen (v12 -> v13)
                r_user = client.post(f"/e/{sid}", data={"n": str(n12), "v": str(v12)})
                assert r_user.status_code == 200 and mod.clicks == 3 and mod.step == 4
                assert _extract_v(r_user.text) == v12 + 1
                # A stale click carrying v11 (from before the bg rebuild) MUST be ignored
                r_stale = client.post(f"/e/{sid}", data={"n": str(n11), "v": str(v11)})
                assert r_stale.status_code == 200 and r_stale.text == ""
                assert mod.clicks == 3 and mod.step == 4

                # Case 13: Two consecutive flushed background rebuilds (e.g. SQL + ffprobe) before a single click with old v
                _, v13, n13 = _extract_sid_v_n(r_user.text)
                mod.shifted = True
                mod.trigger_bg_rebuild(client, sid)
                r_bg1 = client.post(f"/pending/{sid}", data={"v": str(v13)})
                assert _extract_v(r_bg1.text) == v13 + 1
                mod.shifted = False
                mod.trigger_bg_rebuild(client, sid)
                r_bg2 = client.post(f"/pending/{sid}", data={"v": str(v13 + 1)})
                assert _extract_v(r_bg2.text) == v13 + 2
                # Single click from v13 still lands cleanly across both background rebuilds
                r13 = client.post(f"/e/{sid}", data={"n": str(n13), "v": str(v13)})
                assert r13.status_code == 200 and mod.clicks == 4 and mod.step == 5
                assert "STEP 5 OF 4" in r13.text
                # Second stale click with v13 is ignored (bg_snaps cleared)
                r13_dup = client.post(f"/e/{sid}", data={"n": str(n13), "v": str(v13)})
                assert r13_dup.status_code == 200 and r13_dup.text == ""
                assert mod.clicks == 4 and mod.step == 5
    finally:
        os.close(mod.wfd)

    print("web-mid-rebuild-click: ok (all 13 cases passed)")


if __name__ == "__main__":
    main()

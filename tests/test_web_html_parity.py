"""Strict HTML & security parity + benchmark suite for mojoui/hosts/web_html.mojo vs FastHTML web.render().

Compiles tests/parity_app.mojo as a real web module (`mojoui_app.so`) and verifies:
1. Canonical DOM tree parity (every tag, attribute, boolean attr, text node, escaping, security sandbox/allow/refused,
   aria-label placement, GRID 'E' alignment, TABLE dense/compact/snug/tick, BOARD free/zoom/tones, DIALOG early return,
   LAZYLIST rows, ALERT overlay, OOB swaps) across ALL 30+ node kinds on both same-origin and proxy-unknown origins.
2. Partial rebuild parity (`can_partial` + `render_partial` vs Python `can_partial` + `build_partial`).
3. Non-rebuild OOB patch parity (`render_patches` vs Python `changes_of`).
4. Real Starlette TestClient end-to-end tests on the Mojo HTML path: initial render, event click, partial rebuild,
   mid-rebuild click rescue (`bg_btn_snaps` + `find_button`), and ZERO calls to `mod.view()` on the hot path.
5. Realistic 163-node screen render speed comparison: Python (`view` + `json.loads` + FastHTML `render` + `to_xml`)
   vs Mojo (`render_root`), asserting at least 10x speedup.

Run: pixi run python tests/test_web_html_parity.py
"""
import importlib.util
import json
import os
import subprocess
import sys
import time
from html.parser import HTMLParser
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "mojoui/hosts"))

import web  # noqa: E402
from fasthtml.common import to_xml  # noqa: E402

VOID_TAGS = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"}
JSON_ATTRS = {"hx-vals", "data-spot"}


class DomBuilder(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.root = ["__root__", {}, []]
        self.stack = [self.root]

    def handle_starttag(self, tag, attrs):
        d = {}
        for k, v in attrs:
            val = "" if v is None else v
            if k in JSON_ATTRS:
                try:
                    val = json.dumps(json.loads(val), sort_keys=True, separators=(",", ":"))
                except Exception:
                    pass
            elif k == "class":
                val = " ".join(val.split())
            elif k == "style":
                val = ";".join(p.strip() for p in val.split(";") if p.strip())
            if k in d:
                raise AssertionError(f"duplicate attribute {k!r} on <{tag}>")
            if k == "class" and val == "":
                continue  # FastHTML Button(cls="") emits empty class=""
            d[k] = val
        # FastHTML auto-copies id -> name on button/form/img when name isn't passed
        if tag in ("button", "form", "img") and d.get("name") and d.get("name") == d.get("id"):
            del d["name"]
        node = [tag, d, []]
        self.stack[-1][2].append(node)
        if tag not in VOID_TAGS:
            self.stack.append(node)

    def handle_endtag(self, tag):
        if tag in VOID_TAGS:
            return
        while len(self.stack) > 1 and self.stack[-1][0] != tag:
            self.stack.pop()
        if len(self.stack) > 1:
            self.stack.pop()

    def handle_data(self, data):
        if data:
            self.stack[-1][2].append(data)


def parse_dom(html: str):
    p = DomBuilder()
    p.feed(html)
    p.close()
    return p.root


def diff_dom(a, b, path="root"):
    if type(a) is not type(b):
        return f"{path}: type mismatch {type(a).__name__} ({a!r}) vs {type(b).__name__} ({b!r})"
    if isinstance(a, str):
        if a != b:
            return f"{path}: text mismatch\n  mojo: {a!r}\n  py:   {b!r}"
        return None
    if a[0] != b[0]:
        return f"{path}: tag mismatch <{a[0]}> vs <{b[0]}>"
    ka, kb = set(a[1].keys()), set(b[1].keys())
    if ka != kb:
        return f"{path} <{a[0]}>: attr keys mismatch\n  only mojo: {sorted(ka - kb)}\n  only py:   {sorted(kb - ka)}\n  mojo attrs: {a[1]}\n  py attrs:   {b[1]}"
    for k in sorted(ka):
        if a[1][k] != b[1][k]:
            return f"{path} <{a[0]}> @{k}: attr value mismatch\n  mojo: {a[1][k]!r}\n  py:   {b[1][k]!r}"
    if len(a[2]) != len(b[2]):
        return f"{path} <{a[0]}>: child count {len(a[2])} vs {len(b[2])}\n  mojo: {a[2][:3]}\n  py:   {b[2][:3]}"
    for idx, (ca, cb) in enumerate(zip(a[2], b[2])):
        err = diff_dom(ca, cb, f"{path}/{a[0]}[{idx}]")
        if err:
            return err
    return None


def build_parity_module() -> Path:
    out_dir = ROOT / "build/parity/web"
    out_dir.mkdir(parents=True, exist_ok=True)
    so_path = out_dir / "mojoui_app.so"
    sources = [ROOT / "tests/parity_app.mojo", ROOT / "hosts/web_main.mojo"]
    sources.extend((ROOT / "mojoui").glob("*.mojo"))
    sources.extend((ROOT / "mojoui/hosts").glob("*.mojo"))
    if "--rebuild" in sys.argv or not so_path.exists() or any(p.stat().st_mtime > so_path.stat().st_mtime for p in sources):
        # Build web_main.mojo with -I pointing at a tiny shim dir containing app.mojo -> tests/parity_app.mojo
        shim_dir = out_dir / "src"
        shim_dir.mkdir(parents=True, exist_ok=True)
        (shim_dir / "app.mojo").write_text((ROOT / "tests/parity_app.mojo").read_text())
        subprocess.run(
            ["pixi", "run", "mojo", "build", "--emit", "shared-lib",
             "-I", str(shim_dir), "-I", str(ROOT), "-I", str(ROOT / "vendor"),
             str(ROOT / "hosts/web_main.mojo"), "-o", str(so_path)],
            check=True,
        )
    return out_dir


class PyScreen:
    def __init__(self, mod, handle, shape=1, origin="http://127.0.0.1:5001", focus=None, images=None, list_top=None):
        self.mod = mod
        self.handle = handle
        self.nodes = json.loads(mod.view(handle))
        self.shape = shape
        self.origin = origin
        self.focus = focus
        self.images = images or {}
        self.list_top = list_top or {}


def assert_parity(label: str, mojo_html: str, py_html: str):
    err = diff_dom(parse_dom(mojo_html), parse_dom(py_html))
    if err:
        raise AssertionError(f"PARITY FAIL ({label}):\n{err}")


def unpack_root(raw: str):
    hdr, rest = raw.split("\n", 1)
    full_s, alerts_s, lb_s, lr_s = hdr.split(" ")
    lb, lr = int(lb_s), int(lr_s)
    return full_s, alerts_s, rest[:lb], rest[lb : lb + lr], rest[lb + lr :]


def unpack_patches(raw: str):
    hdr, rest = raw.split("\n", 1)
    li_s, lb_s = hdr.split(" ")
    li, lb = int(li_s), int(lb_s)
    return rest[:li], rest[li : li + lb], rest[li + lb :]


def main():
    out_dir = build_parity_module()
    spec = importlib.util.spec_from_file_location("mojoui_app", out_dir / "mojoui_app.so")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    mod.set_icons(json.dumps(web.ICONS))

    h = mod.new_session()
    try:
        # 1. Full 30-kind parity (normal origin + proxy-unknown origin + alert active + focus + img_vers + list_top)
        for origin_label, origin in [("local-origin", "http://127.0.0.1:5001"), ("proxy-unknown", "")]:
            sc = PyScreen(mod, h, shape=3, origin=origin, focus=None, images={10: 2}, list_top={})
            # Find FIELD and IMAGE and LAZYLIST indices dynamically
            field_i = next(i for i, n in enumerate(sc.nodes) if n["kind"] == web.FIELD)
            img_i = next(i for i, n in enumerate(sc.nodes) if n["kind"] == web.IMAGE)
            list_i = next(i for i, n in enumerate(sc.nodes) if n["kind"] == web.LAZYLIST)
            sc.focus = field_i
            sc.images = {img_i: 4}
            sc.list_top = {list_i: 128}
            raw = mod.render_root(
                h, "sid-1", sc.shape, sc.focus, sc.origin,
                json.dumps({str(k): v for k, v in sc.images.items()}),
                json.dumps({str(k): v for k, v in sc.list_top.items()}),
            )
            full_s, alerts_s, btns_s, root_html, overlay_html = unpack_root(raw)
            assert "\x1f" in root_html, "expected U+001F inside root_html to verify framing safety"
            py_root_html = to_xml(web.render(sc, 0, "sid-1"), indent=False)
            assert_parity(f"root-all-30-kinds/{origin_label}", root_html, py_root_html)
            assert full_s == ("1" if (sc.nodes[0]["grows"] or sc.nodes[0]["fills"]) else "0")
            assert alerts_s == "0"
            assert overlay_html == ""
            # Also verify OOB single-node render on GRID 'E' last-column child!
            grid_i = next(i for i, n in enumerate(sc.nodes) if n["kind"] == web.GRID and n["hint"] == "E")
            last_col_child = sc.nodes[grid_i]["children"][1]
            mojo_ge = mod.render_node(h, last_col_child, "sid-1", sc.shape, -1, sc.origin, "{}", "{}", 1)
            py_ge_el = web.render(sc, last_col_child, "sid-1")
            py_ge_el.attrs["style"] = (py_ge_el.attrs.get("style", "") + ";" if py_ge_el.attrs.get("style") else "") + "justify-self:end;text-align:right"
            py_ge_el.attrs["hx-swap-oob"] = "true"
            assert_parity(f"grid-E-oob/{origin_label}", mojo_ge, to_xml(py_ge_el, indent=False))

        # 2. Non-rebuild patch parity (MSG_INC on btn-plain) + LAZYLIST rows parity
        sc0 = PyScreen(mod, h)
        btn_plain = next(i for i, n in enumerate(sc0.nodes) if n["name"] == "btn-plain")
        d_inc = json.loads(mod.event(h, btn_plain, 0, "", 0))
        assert not d_inc["rebuild"] and len(d_inc["patches"]) > 0, f"expected patch diff, got {d_inc}"
        raw_p = mod.render_patches(h, "sid-1", 3, "http://127.0.0.1:5001", json.dumps(d_inc["patches"]), "{}", "{}", btn_plain, "", 0)
        imgs_s, btns_s, oob_html = unpack_patches(raw_p)
        sc1 = PyScreen(mod, h, shape=3)
        p_node = d_inc["patches"][0]["node"]
        py_el = web.render(sc1, p_node, "sid-1")
        py_el.attrs["hx-swap-oob"] = "true"
        list_i = next(i for i, n in enumerate(sc1.nodes) if n["kind"] == web.LAZYLIST)
        py_rows = web.rows_div(sc1, list_i, "sid-1", 0)
        py_rows.attrs["hx-swap-oob"] = "true"
        assert_parity("non-rebuild-patch+lazylist", oob_html, to_xml(py_el, indent=False) + to_xml(py_rows, indent=False))

        # 3. Verify find_button & btn_snap
        btns = json.loads(btns_s)
        hit = next((b for b in btns if b[1] == "btn-plain"), None)
        assert hit is not None, f"btn-plain missing from btn_snap: {btns}"
        assert mod.find_button(h, hit[1], hit[2], hit[3]) == hit[0]
        assert mod.find_button(h, "no-such", 1, "x") == -1

        # 4. Alert overlay parity + find_button refused while ALERT is present
        btn_alert = next(i for i, n in enumerate(sc1.nodes) if n["name"] == "btn-alert")
        _ = json.loads(mod.event(h, btn_alert, 0, "", 0))
        sc_al = PyScreen(mod, h, shape=4)
        raw_al = mod.render_root(h, "sid-1", 4, -1, "http://127.0.0.1:5001", "{}", "{}")
        _, alerts_s, _, root_al, overlay_al = unpack_root(raw_al)
        assert alerts_s == "1", "expected has_alerts=1"
        al_idx = next(i for i, n in enumerate(sc_al.nodes) if n["kind"] == web.ALERT)
        assert_parity("alert-overlay", overlay_al, to_xml(web.render_alert(sc_al, al_idx, "sid-1"), indent=False))
        assert mod.find_button(h, hit[1], hit[2], hit[3]) == -1, "find_button must return -1 while ALERT is open"
        # Close alert again
        btn_alert2 = next(i for i, n in enumerate(sc_al.nodes) if n["name"] == "btn-alert")
        _ = json.loads(mod.event(h, btn_alert2, 0, "", 0))

        # 5. Partial rebuild parity (mode=2)
        sc_pre = PyScreen(mod, h, shape=5)
        btn_part = next(i for i, n in enumerate(sc_pre.nodes) if n["name"] == "btn-partial")
        _ = json.loads(mod.event(h, btn_part, 0, "", 0))  # enter mode 2 (full rebuild)
        sc_p0 = PyScreen(mod, h, shape=6)
        btn_add = next(i for i, n in enumerate(sc_p0.nodes) if n["name"] == "add-btn")
        d_part = json.loads(mod.event(h, btn_add, 0, "", 0))
        assert d_part.get("partial"), f"expected partial diff in mode 2, got {d_part}"
        ok_p = mod.can_partial(h, 0, 1 if (sc_p0.nodes[0]["grows"] or sc_p0.nodes[0]["fills"]) else 0,
                               json.dumps(d_part["kept"]), json.dumps(d_part["resync"]), json.dumps(d_part["patches"]))
        assert ok_p == "1", "expected can_partial == 1 in mode 2"
        res_p = json.loads(mod.render_partial(
            h, "sid-1", 7, "http://127.0.0.1:5001",
            json.dumps(d_part["kept"]), json.dumps(d_part["resync"]), json.dumps(d_part["patches"]),
            "{}", "{}", btn_add, "", 0,
        ))
        sc_p1 = PyScreen(mod, h, shape=7)
        assert len(res_p["sync"]) == len(d_part["resync"]) and len(res_p["sync"]) > 0
        for (mj, mspecs), pj in zip(res_p["sync"], d_part["resync"]):
            assert mj == pj
            for mspec, c in zip(mspecs, sc_p1.nodes[pj]["children"]):
                if d_part["kept"][c] >= 0:
                    assert mspec == c
                else:
                    assert_parity(f"partial-new-node-{c}", mspec, to_xml(web.render(sc_p1, c, "sid-1"), indent=False))

        # 6. Realistic 163-node screen parity & benchmark (mode=1)
        h2 = mod.new_session()
        try:
            sc_b0 = PyScreen(mod, h2)
            btn_bench = next(i for i, n in enumerate(sc_b0.nodes) if n["name"] == "btn-bench")
            _ = json.loads(mod.event(h2, btn_bench, 0, "", 0))
            sc_bench = PyScreen(mod, h2, shape=2, origin="http://127.0.0.1:5001")
            raw_b = mod.render_root(h2, "sid-b", 2, -1, "http://127.0.0.1:5001", "{}", "{}")
            _, _, _, root_b, _ = unpack_root(raw_b)
            assert_parity("bench-163-nodes", root_b, to_xml(web.render(sc_bench, 0, "sid-b"), indent=False))

            N = 100
            t0 = time.perf_counter()
            for _ in range(N):
                raw_v = mod.view(h2)
                sc_bench.nodes = json.loads(raw_v)
                _ = to_xml(web.render(sc_bench, 0, "sid-b"), indent=False)
            py_us = (time.perf_counter() - t0) * 1e6 / N

            t0 = time.perf_counter()
            for _ in range(N):
                _ = mod.render_root(h2, "sid-b", 2, -1, "http://127.0.0.1:5001", "{}", "{}")
            mojo_us = (time.perf_counter() - t0) * 1e6 / N
            speedup = py_us / max(mojo_us, 0.1)
            print(f"web_html_parity: ALL 30+ KINDS + PARTIAL + ALERT PARITY OK ({len(sc_bench.nodes)} bench nodes) | Python+FastHTML={py_us:.1f} us vs Mojo={mojo_us:.1f} us ({speedup:.1f}x faster)")
            assert speedup >= 10.0, f"expected >= 10x speedup, got {speedup:.1f}x ({py_us:.1f} vs {mojo_us:.1f} us)"
        finally:
            mod.close(h2)
    finally:
        mod.close(h)

    # 5. End-to-end TestClient test through real web.make_app() verifying:
    #    - index + click patch + partial rebuild + mid-rebuild click rescue (bg_btn_snaps + find_button)
    #    - ZERO mod.view() calls on the entire hot path!
    os.environ["MOJOUI_SHARED_LOCK"] = "0"
    sys.modules.pop("mojoui_app", None)
    app = web.make_app(out_dir)
    real_mod = sys.modules["mojoui_app"]
    view_calls = [0]
    orig_view = real_mod.view

    def counting_view(handle):
        view_calls[0] += 1
        return orig_view(handle)

    real_mod.view = counting_view
    from starlette.testclient import TestClient
    import re
    with TestClient(app, base_url="http://127.0.0.1:5001", client=("127.0.0.1", 50000)) as client:
        r = client.get("/?boot=1")
        assert r.status_code == 200 and 'id="mojoui-root"' in r.text and 'data-tag="btn-plain"' in r.text
        sid = re.search(r'data-sid="([^"]+)"', r.text).group(1)

        def find_tag_idx(html, tag):
            m = re.search(rf'id="n(\d+)"[^>]*data-tag="{tag}"', html) or re.search(rf'data-tag="{tag}"[^>]*id="n(\d+)"', html)
            assert m, f"tag {tag!r} not found"
            return int(m.group(1))

        # 5a. Non-rebuild click patch + /rows/{sid}/{list_idx} + /wait/{sid}?inline=1 on a patch update!
        btn_idx = find_tag_idx(r.text, "btn-plain")
        r2 = client.post(f"/e/{sid}", data={"n": str(btn_idx), "v": "0", "second": "0", "text": "", "number": "0"})
        assert r2.status_code == 200 and "Head 1" in r2.text and 'hx-swap-oob="true"' in r2.text, f"unexpected patch reply: {r2.text[:300]}"

        # /rows/{sid}/{list_idx}: LazyList scroll served directly by Mojo render_rows
        m_list = re.search(r'id="n(\d+)"[^>]*data-kind="list"', r.text) or re.search(r'data-kind="list"[^>]*id="n(\d+)"', r.text)
        assert m_list, "LazyList not found in rendered HTML"
        list_idx = int(m_list.group(1))
        r_rows = client.post(f"/rows/{sid}/{list_idx}", data={"top": "64", "v": "0"})
        assert r_rows.status_code == 200 and f'id="rows{list_idx}"' in r_rows.text and "Row #0 &lt;a&amp;b&gt;" in r_rows.text, f"unexpected /rows reply: {r_rows.text[:300]}"

        # /frame/{sid}/{canvas_idx}: Canvas draw uses _node_meta with 0 mod.view() calls
        m_cvs = re.search(r'id="n(\d+)"[^>]*data-kind="canvas"', r.text) or re.search(r'data-kind="canvas"[^>]*id="n(\d+)"', r.text)
        assert m_cvs, "Canvas not found in rendered HTML"
        cvs_idx = int(m_cvs.group(1))
        r_frm = client.get(f"/frame/{sid}/{cvs_idx}?w=64&h=48&scale=1&v=0")
        assert r_frm.status_code == 200 and r_frm.headers.get("content-type", "").startswith("image/png"), f"unexpected /frame: {r_frm.status_code} {r_frm.headers}"

        def _find_sessions(fn):
            seen, todo = set(), [fn]
            while todo:
                cur = todo.pop()
                if id(cur) in seen:
                    continue
                seen.add(id(cur))
                if isinstance(cur, dict) and sid in cur:
                    return cur
                for c in (getattr(cur, "__closure__", None) or ()):
                    try:
                        todo.append(c.cell_contents)
                    except ValueError:
                        pass
            raise AssertionError("could not locate sessions dict")

        ev_route = next(rt for rt in app.routes if getattr(rt, "path", "") == "/e/{sid}")
        sess = _find_sessions(ev_route.endpoint)[sid]

        # /wait/{sid}?inline=1 on a non-rebuild patch update (regressed if changes_of returns NotStr instead of Safe!)
        with sess.lock:
            d_wait_p = json.loads(real_mod.event(sess.handle, btn_idx, 0, "", 0))
            assert not d_wait_p["rebuild"] and len(d_wait_p["patches"]) > 0
            sess.pending = d_wait_p
            sess.invalidate_nodes()
        r_wait_p = client.get(f"/wait/{sid}?inline=1&v=0")
        assert r_wait_p.status_code == 200 and r_wait_p.headers.get("x-mojoui-wait") == "html", f"unexpected /wait patch: {r_wait_p.status_code} {r_wait_p.headers} {r_wait_p.text[:200]}"
        assert "Head 2" in r_wait_p.text and 'hx-swap-oob="true"' in r_wait_p.text

        # 5b. Switch to partial-rebuild screen (mode 2) -> full rebuild bumps v to 1, then Add triggers partial rebuild -> v=2!
        part_idx = find_tag_idx(r.text, "btn-partial")
        r3 = client.post(f"/e/{sid}", data={"n": str(part_idx), "v": "0", "second": "0", "text": "", "number": "0"})
        assert r3.status_code == 200 and 'data-tag="add-btn"' in r3.text and 'value="1"' in r3.text
        add_idx = find_tag_idx(r3.text, "add-btn")
        r4 = client.post(f"/e/{sid}", data={"n": str(add_idx), "v": "1", "second": "0", "text": "", "number": "0"})
        assert r4.status_code == 200 and 'id="mojoui-part"' in r4.text and '"v":2' in r4.text.replace(" ", ""), f"expected partial rebuild: {r4.text[:300]}"

        # /wait/{sid}?inline=1 on a partial rebuild -> returns JSON 'part' payload cleanly
        with sess.lock:
            d_wait_part = json.loads(real_mod.event(sess.handle, add_idx + 1, 0, "", 0))
            assert d_wait_part.get("partial")
            sess.pending = d_wait_part
            sess.invalidate_nodes()
        r_wait_part = client.get(f"/wait/{sid}?inline=1&v=2")
        assert r_wait_part.status_code == 200 and r_wait_part.headers.get("x-mojoui-wait") == "part"
        part_json = r_wait_part.json()
        assert part_json["prev"] == 2 and part_json["v"] == 3 and len(part_json["sync"]) > 0

        # 5c. REAL mid-rebuild click rescue on Mojo HTML path (both pending rebuild AND post-/pending bg_btn_snaps):
        target_old_idx = find_tag_idx(r3.text, "target-btn") + 2  # shifted +2 after r4 (v=2) and r_wait_part (v=3)
        # Case 1: Pending background rebuild before /pending flushes -> rescues via s.sent_buttons + mod.find_button
        with sess.lock:
            d_bg = json.loads(real_mod.event(sess.handle, add_idx + 2, 0, "", 0))
            assert d_bg.get("rebuild")
            sess.pending = {"rebuild": True}
            sess.invalidate_nodes()
        r5 = client.post(f"/e/{sid}", data={"n": str(target_old_idx), "v": "3", "second": "0", "text": "", "number": "0"})
        assert r5.status_code == 200 and "Clicks: 1" in r5.text, f"mid-rebuild click rescue (pending) failed: {r5.text[:300]}"

        # Case 2: Background rebuild ALREADY flushed by /pending -> rescues via s.bg_btn_snaps[v3] + mod.find_button
        v3 = int(re.search(r'name="v"[^>]*value="(\d+)"', r5.text).group(1))
        add_idx3 = find_tag_idx(r5.text, "add-btn")
        target_idx3 = find_tag_idx(r5.text, "target-btn")
        with sess.lock:
            d_bg2 = json.loads(real_mod.event(sess.handle, add_idx3, 0, "", 0))
            assert d_bg2.get("rebuild")
            sess.pending = {"rebuild": True}
            sess.invalidate_nodes()
        r_pend = client.post(f"/pending/{sid}", data={"v": str(v3)})
        assert r_pend.status_code == 200 and f'value="{v3 + 1}"' in r_pend.text
        r6 = client.post(f"/e/{sid}", data={"n": str(target_idx3), "v": str(v3), "second": "0", "text": "", "number": "0"})
        assert r6.status_code == 200 and "Clicks: 2" in r6.text, f"mid-rebuild click rescue (bg_btn_snaps) failed: {r6.text[:300]}"
        # Duplicate stale click with same v3 MUST be ignored (bg_btn_snaps single-use cleared)
        r6_dup = client.post(f"/e/{sid}", data={"n": str(target_idx3), "v": str(v3), "second": "0", "text": "", "number": "0"})
        assert r6_dup.status_code == 200 and r6_dup.text == "", f"duplicate stale click must be ignored: {r6_dup.text!r}"

        # 5d. Stale click with unknown v=999 must still be ignored safely
        r_stale = client.post(f"/e/{sid}", data={"n": str(add_idx), "v": "999", "second": "0", "text": "", "number": "0"})
        assert r_stale.status_code == 200 and r_stale.text == "", f"stale v=999 must be ignored, got {r_stale.text!r}"

        # 5e. Closed-session UAF guard: once s.closed is True, _node_meta MUST return None without touching mod.node_meta(s.handle)
        meta_calls = [0]
        orig_meta = real_mod.node_meta

        def counting_meta(handle, idx):
            meta_calls[0] += 1
            return orig_meta(handle, idx)

        real_mod.node_meta = counting_meta
        try:
            # Locate _node_meta closure helper directly and verify closed session never calls mod.node_meta
            def _find_node_meta(fn):
                seen, todo = set(), [fn]
                while todo:
                    cur = todo.pop()
                    if id(cur) in seen:
                        continue
                    seen.add(id(cur))
                    if callable(cur) and getattr(cur, "__name__", "") == "_node_meta":
                        return cur
                    for c in (getattr(cur, "__closure__", None) or ()):
                        try:
                            todo.append(c.cell_contents)
                        except ValueError:
                            pass
                raise AssertionError("could not locate _node_meta helper")

            nm_fn = _find_node_meta(ev_route.endpoint)
            assert nm_fn(sess, 0) is not None and meta_calls[0] == 1
            meta_calls[0] = 0
            sess.closed = True
            assert nm_fn(sess, 0) is None, "_node_meta must return None on a closed session"
            assert meta_calls[0] == 0, f"_node_meta called mod.node_meta {meta_calls[0]} times on a closed session!"
            sess.closed = False  # restore so TestClient lifespan cleanup closes handle cleanly
        finally:
            real_mod.node_meta = orig_meta

        assert view_calls[0] == 0, f"hot path called mod.view() {view_calls[0]} times (expected 0)!"
    print("web_html_parity: TestClient hot path (/e, /rows, /frame, /wait?inline=1, click rescue, closed-session guard) OK (0 mod.view() calls)")


if __name__ == "__main__":
    main()

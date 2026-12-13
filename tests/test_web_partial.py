"""Web partial DOM updates (Diff.partial) and 1-RTT /wait?inline=1 (goal 106).

    pixi run python tests/test_web_partial.py

Covers:
1. Browser (Playwright Chromium + bundled htmx.min.js + EFFECTS_JS from mojoui/hosts/web.py):
   - Removed leading sibling whose old id collides with a shifted kept node's new id (BANNER removed, kept nodes shift down).
   - Two sequential htmx:oobAfterSwap #mojoui-part swaps apply immediately (swap 1 applies swap 1, swap 2 applies swap 2).
   - Failed applyPart mutates ZERO DOM nodes and triggers window.mojouiPending(true) with full=1 recovery.
2. Server (mojoui.hosts.web.make_app via TestClient against a scripted mock mojoui_app):
   - /wait/{sid}?inline=1&v=... delivers JSON partial updates (X-Mojoui-Wait: part) for partial rebuilds and HTML for full rebuilds.
   - /e/{sid} merges pending non-rebuild patches into a partial rebuild instead of dropping them.
   - /pending/{sid} with full=1 returns a full #mojoui-root even when s.pending is None.
   - can_partial rejects NO_PARTIAL_KINDS (DIALOG, TOAST, POPOVER, MENU, LAZYLIST, WEBCOMP, ROUTE), newly built/patched CLIPBOARD,
     and shifted IMAGE, while allowing kept unchanged CLIPBOARD.
   - merge composes patches + partial, partial + patches, partial + partial, and partial + full rebuild.
Prints "web_partial: ok".
"""

import http.server
import importlib.util
import json
import re
import sys
import tempfile
import threading
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "scripts"))


def load_web_module():
    spec = importlib.util.spec_from_file_location("mojoui_web_test", ROOT / "mojoui" / "hosts" / "web.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def test_browser_apply_part(web_mod):
    import drive
    from playwright.sync_api import sync_playwright

    htmx = (ROOT / "mojoui" / "hosts" / "static" / "htmx.min.js").read_bytes()
    # Keep only the partial-update + mojouiPending IIFEs from EFFECTS_JS (stop before the live /wait loop)
    effects_src = web_mod.EFFECTS_JS.split("(() => {\n  let running = false", 1)[0]

    page_html = f"""<!doctype html>
<html><head><meta name="htmx-config" content='{{"disableInheritance": true, "defaultSettleDelay": 0}}'>
<script src="/htmx.js"></script>
<script>
window.mojouiLane = () => document.body;
{effects_src}
</script>
</head><body>
<input type="hidden" id="mojoui-v" value="1">
<i id="mojoui-part" hidden></i>
<main id="mojoui-root" data-sid="test-sid">
  <div id="n0" data-kind="vstack">
    <p id="n1" data-node="1">BANNER</p>
    <p id="n2" data-node="2">OLD2</p>
    <button id="n3" data-node="3" hx-vals='{{"n": 3}}'>KEEP_A</button>
    <button id="n4" data-node="4" hx-vals='{{"n": 4}}'>KEEP_B</button>
  </div>
</main>
</body></html>""".encode("utf-8")

    swaps = {
        "/swap1": json.dumps({
            "prev": 1, "v": 2,
            "ren": [[3, 1], [4, 2]],
            "sync": [[0, [1, 2]]],
            "upd": [],
        }),
        "/swap2": json.dumps({
            "prev": 2, "v": 3,
            "ren": [],
            "sync": [[0, [1, 2, '<p id="n3" data-node="3">ADDED_C</p>']]],
            "upd": [],
        }),
    }

    def oob_part(payload):
        esc = payload.replace("&", "&amp;").replace('"', "&quot;").replace("<", "&lt;").replace(">", "&gt;")
        return f'<i id="mojoui-part" hidden hx-swap-oob="true" data-part="{esc}"></i>'.encode("utf-8")

    class H(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path == "/htmx.js":
                body, ct = htmx, "application/javascript"
            else:
                body, ct = page_html, "text/html; charset=utf-8"
            self.send_response(200)
            self.send_header("Content-Type", ct)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_POST(self):
            ln = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(ln).decode("utf-8", "replace")
            if self.path in swaps:
                body = oob_part(swaps[self.path])
            elif self.path.startswith("/pending/"):
                body = f'<div id="pending-seen" hx-swap-oob="true">{raw}</div>'.encode("utf-8")
            else:
                body = b""
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *a):
            pass

    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
    port = srv.server_address[1]
    t = threading.Thread(target=srv.serve_forever, daemon=True)
    t.start()
    try:
        with sync_playwright() as p:
            b = p.chromium.launch(executable_path=drive.CHROMIUM, headless=True)
            page = b.new_page()
            page.goto(f"http://127.0.0.1:{port}/", wait_until="load")

            # 1 & 2. Sequential htmx:oobAfterSwap #mojoui-part swaps + leading-sibling removal with ID collision
            page.evaluate("() => htmx.ajax('POST', '/swap1', { swap: 'none', source: document.body })")
            page.wait_for_function("() => document.getElementById('mojoui-v').value === '2'")
            state1 = page.evaluate("""() => ({
                v: document.getElementById('mojoui-v').value,
                ids: [...document.getElementById('n0').children].map(c => [c.id, c.textContent, c.dataset.node, c.getAttribute('hx-vals')]),
                bannerGone: !document.body.textContent.includes('BANNER'),
            })""")
            assert state1["v"] == "2", state1
            assert state1["bannerGone"], f"removed BANNER survived: {state1}"
            assert state1["ids"] == [
                ["n1", "KEEP_A", "1", '{"n":1}'],
                ["n2", "KEEP_B", "2", '{"n":2}'],
            ], f"unexpected state after swap1: {state1}"

            page.evaluate("() => htmx.ajax('POST', '/swap2', { swap: 'none', source: document.body })")
            page.wait_for_function("() => document.getElementById('mojoui-v').value === '3'")
            state2 = page.evaluate("""() => ({
                v: document.getElementById('mojoui-v').value,
                ids: [...document.getElementById('n0').children].map(c => [c.id, c.textContent]),
            })""")
            assert state2["v"] == "3", state2
            assert state2["ids"] == [["n1", "KEEP_A"], ["n2", "KEEP_B"], ["n3", "ADDED_C"]], f"unexpected state after swap2: {state2}"

            # 3. Failed applyPart mutates ZERO DOM nodes
            res = page.evaluate("""() => {
                const ok = window.mojouiApplyPart({
                    prev: 3, v: 4,
                    ren: [[1, 10]],
                    sync: [[999, []]],
                    upd: [],
                });
                return {
                    ok,
                    v: document.getElementById('mojoui-v').value,
                    n1Text: document.getElementById('n1') ? document.getElementById('n1').textContent : null,
                    n10Exists: !!document.getElementById('n10'),
                };
            }""")
            assert res["ok"] is False, res
            assert res["v"] == "3", f"v mutated on failed applyPart: {res}"
            assert res["n1Text"] == "KEEP_A" and not res["n10Exists"], f"DOM partially mutated on failure: {res}"

            # 4. OOB swap failure calls mojouiPending(true)
            oob_fail = page.evaluate("""() => {
                let calledWith = 'NOT_CALLED';
                window.mojouiPending = arg => { calledWith = arg; return Promise.resolve(); };
                const part = document.getElementById('mojoui-part');
                part.dataset.part = JSON.stringify({ prev: 99, v: 100, ren: [], sync: [], upd: [] });
                document.dispatchEvent(new CustomEvent('htmx:oobAfterSwap', { detail: { target: part } }));
                return calledWith;
            }""")
            assert oob_fail is True, f"expected mojouiPending(true) on failed OOB part, got {oob_fail!r}"
            b.close()
    finally:
        srv.shutdown()


def make_node(kind, text="", children=None, msg=0, value=0, hint="", name="", grows=False, fills=False):
    return {
        "kind": kind, "text": text, "msg": msg, "style": 0, "spacing": 8, "value": value,
        "hint": hint, "msg2": 0, "size": 0, "pad_v": 0, "pad_h": 0, "w": 0, "h": 0,
        "min_w": 0, "max_w": 0, "grows": grows, "fills": fills, "align_items": 0,
        "justify_items": 0, "name": name, "tip": "", "a11y_name": "",
        "width_from_parent": False, "height_from_parent": False,
        "x": 0, "y": 0, "options": [], "children": list(children or []),
    }


def test_server_partial_and_recovery(web_mod):
    from starlette.testclient import TestClient

    VSTACK, TEXT, BUTTON = web_mod.VSTACK, web_mod.TEXT, web_mod.BUTTON
    DIALOG, TOAST, POPOVER, MENU = web_mod.DIALOG, web_mod.TOAST, web_mod.POPOVER, web_mod.MENU
    LAZYLIST, WEBCOMP, ROUTE, CLIPBOARD, IMAGE = web_mod.LAZYLIST, web_mod.WEBCOMP, web_mod.ROUTE, web_mod.CLIPBOARD, web_mod.IMAGE
    SET_TEXT = web_mod.SET_TEXT

    with tempfile.TemporaryDirectory() as td:
        td_path = Path(td)
        (td_path / "mojoui_app.py").write_text(
            'import json\n'
            'STATE = {"nodes": [], "next_event_diff": {"rebuild": False, "patches": []}, "next_poll_diff": {"rebuild": False, "patches": []}}\n'
            'def title(h): return "PartialTest"\n'
            'def new_session(): return 1\n'
            'def close(h): pass\n'
            'def view(h): return json.dumps(STATE["nodes"])\n'
            'def event(h, n, second, text, number): return json.dumps(STATE["next_event_diff"])\n'
            'def poll(h): return json.dumps(STATE["next_poll_diff"])\n'
            'def busy(h): return 0\n'
            'def theme(h): return "\x1f\x1f\x1f"\n'
            'def theme_key(h): return "default"\n'
            'def appearance(h, dark): return json.dumps({"rebuild": False, "patches": []})\n'
            'def resize(h, w, h2): return json.dumps({"rebuild": False, "patches": []})\n'
            'def take_commands(h): return "[]"\n'
            'def take_download(h): return ""\ndef rows(h, n, first, count): return "[]"\n'
        )
        sys.modules.pop("mojoui_app", None)
        app = web_mod.make_app(td)
        import mojoui_app as mock_mod

        def set_screen(nodes):
            mock_mod.STATE["nodes"] = nodes

        # Initial screen: VStack(Text("hello"), Button("go"), Clipboard)
        set_screen([
            make_node(VSTACK, children=[1, 2, 3]),
            make_node(TEXT, text="hello"),
            make_node(BUTTON, text="go", msg=1),
            make_node(CLIPBOARD, text="", value=0),
        ])

        client = TestClient(app, base_url="http://127.0.0.1:8000", client=("127.0.0.1", 50000))
        r = client.get("/?boot=1")
        assert r.status_code == 200, (r.status_code, r.text[:500])
        m = re.search(r'data-sid="([^"]+)"', r.text)
        assert m, ("no sid", r.text[-600:])
        sid = m.group(1)
        mv = re.search(r'(?:id="mojoui-v"[^>]*value="(\d+)"|value="(\d+)"[^>]*id="mojoui-v")', r.text)
        assert mv, ("no mojoui-v", r.text)
        v0 = int(mv.group(1) or mv.group(2))

        # 1. Partial rebuild via /e/{sid}: append a Text node, keeping unchanged CLIPBOARD
        set_screen([
            make_node(VSTACK, children=[1, 2, 4, 3]),
            make_node(TEXT, text="hello"),
            make_node(BUTTON, text="go", msg=1),
            make_node(CLIPBOARD, text="", value=0),
            make_node(TEXT, text="appended"),
        ])
        mock_mod.STATE["next_event_diff"] = {
            "rebuild": True, "partial": True,
            "kept": [0, 1, 2, 3, -1], "resync": [0], "patches": [],
        }
        r = client.post(f"/e/{sid}", data={"n": 2, "v": v0})
        assert r.status_code == 200, (r.status_code, r.text[:500])
        assert 'data-part=' in r.text and 'id="mojoui-root"' not in r.text, f"expected partial OOB marker (not full rebuild), got: {r.text[:300]}"
        assert "appended" in r.text
        v1 = v0 + 1

        # 2. /pending/{sid} with full=1 recovers even when s.pending is None
        r = client.post(f"/pending/{sid}", data={"v": v0, "full": 1})
        assert r.status_code == 200, (r.status_code, r.text[:500])
        assert 'id="mojoui-root"' in r.text, f"expected full root recovery on full=1, got: {r.text[:300]}"
        v2 = v1 + 1

        # 3. can_partial rejects NO_PARTIAL_KINDS (DIALOG, TOAST, POPOVER, MENU, LAZYLIST, WEBCOMP, ROUTE)
        for bad_kind, label in ((TOAST, "toast"), (DIALOG, "dialog"), (POPOVER, "popover"), (MENU, "menu"),
                                (LAZYLIST, "lazylist"), (WEBCOMP, "webcomp"), (ROUTE, "route")):
            set_screen([
                make_node(VSTACK, children=[1, 2]),
                make_node(TEXT, text="hello"),
                make_node(bad_kind, text=label),
            ])
            mock_mod.STATE["next_event_diff"] = {
                "rebuild": True, "partial": True,
                "kept": [0, 1, -1], "resync": [0], "patches": [],
            }
            r = client.post(f"/e/{sid}", data={"n": 0, "v": v2})
            assert 'id="mojoui-root"' in r.text, f"expected full rebuild for {label}, got: {r.text[:300]}"
            v2 += 1

        # 4. Patched CLIPBOARD forces full rebuild (so copyAsked runs)
        set_screen([
            make_node(VSTACK, children=[1, 2]),
            make_node(TEXT, text="hello"),
            make_node(CLIPBOARD, text="copied!", value=1),
        ])
        mock_mod.STATE["next_event_diff"] = {
            "rebuild": True, "partial": True,
            "kept": [0, 1, 2], "resync": [], "patches": [{"node": 2, "op": SET_TEXT}],
        }
        r = client.post(f"/e/{sid}", data={"n": 0, "v": v2})
        assert 'id="mojoui-root"' in r.text, f"expected full rebuild for patched CLIPBOARD, got: {r.text[:300]}"
        v2 += 1

        # 5. Shifted IMAGE forces full rebuild (keeps /img/<sid>/<index> accurate)
        set_screen([
            make_node(VSTACK, children=[1, 2]),
            make_node(TEXT, text="new-first"),
            make_node(IMAGE, text="pic"),
        ])
        mock_mod.STATE["next_event_diff"] = {
            "rebuild": True, "partial": True,
            "kept": [0, -1, 1], "resync": [0], "patches": [],
        }
        r = client.post(f"/e/{sid}", data={"n": 0, "v": v2})
        assert 'id="mojoui-root"' in r.text, f"expected full rebuild for shifted IMAGE, got: {r.text[:300]}"
        v2 += 1

        # Access live session and merge() from the app's route closures
        sessions_dict = None
        merge_fn = None
        def walk_fn(fn, seen):
            nonlocal sessions_dict, merge_fn
            if not callable(fn) or id(fn) in seen:
                return
            seen.add(id(fn))
            cl = getattr(fn, "__closure__", None) or ()
            code = getattr(fn, "__code__", None)
            if code and cl:
                free = dict(zip(code.co_freevars, [c.cell_contents for c in cl]))
                if "sessions" in free and isinstance(free["sessions"], dict):
                    sessions_dict = free["sessions"]
                if "merge" in free and callable(free["merge"]):
                    merge_fn = free["merge"]
                for val in free.values():
                    if callable(val):
                        walk_fn(val, seen)
        for route in app.routes:
            walk_fn(getattr(route, "endpoint", None), set())
        assert sessions_dict is not None and sid in sessions_dict and merge_fn is not None
        sess = sessions_dict[sid]

        # 6. merge() composition unit checks (patches+partial, partial+patches, partial+partial, partial+full)
        m1 = merge_fn(
            {"rebuild": False, "patches": [{"node": 2, "op": SET_TEXT}]},
            {"rebuild": True, "partial": True, "kept": [0, 2, -1], "resync": [0], "patches": []},
        )
        assert m1["partial"] and m1["patches"] == [{"node": 1, "op": SET_TEXT}], m1
        m2 = merge_fn(
            {"rebuild": True, "partial": True, "kept": [0, 2], "resync": [0], "patches": [{"node": 1, "op": SET_TEXT}]},
            {"rebuild": True, "partial": True, "kept": [0, -1, 1], "resync": [0], "patches": []},
        )
        assert m2["partial"] and m2["kept"] == [0, -1, 2] and m2["patches"] == [{"node": 2, "op": SET_TEXT}], m2
        m3 = merge_fn(m2, {"rebuild": True})
        assert m3["rebuild"] and not m3.get("partial"), m3

        # 7. /e/{sid} merges pending non-rebuild patches into partial rebuild instead of dropping them
        set_screen([
            make_node(VSTACK, children=[1, 2]),
            make_node(TEXT, text="updated-by-pending"),
            make_node(TEXT, text="added-by-event"),
        ])
        sess.pending = {"rebuild": False, "patches": [{"node": 1, "op": SET_TEXT}]}
        mock_mod.STATE["next_event_diff"] = {
            "rebuild": True, "partial": True,
            "kept": [0, 1, -1], "resync": [0], "patches": [],
        }
        r = client.post(f"/e/{sid}", data={"n": 0, "v": v2})
        assert 'data-part=' in r.text and 'id="mojoui-root"' not in r.text, f"expected partial after merging pending patch (not full rebuild): {r.text[:300]}"
        assert "updated-by-pending" in r.text, f"pending patch was dropped by /e partial: {r.text[:400]}"
        assert "added-by-event" in r.text
        v2 += 1

        # 8. /wait/{sid}?inline=1&v=... returns X-Mojoui-Wait: part JSON directly
        set_screen([
            make_node(VSTACK, children=[1, 2, 3]),
            make_node(TEXT, text="updated-by-pending"),
            make_node(TEXT, text="added-by-event"),
            make_node(TEXT, text="streamed-inline"),
        ])
        sess.invalidate_nodes()
        sess.pending = {
            "rebuild": True, "partial": True,
            "kept": [0, 1, 2, -1], "resync": [0], "patches": [],
        }
        r = client.get(f"/wait/{sid}?inline=1&v={v2}")
        assert r.status_code == 200, (r.status_code, r.text[:500])
        assert r.headers.get("X-Mojoui-Wait") == "part", f"expected part header, got {r.headers}"
        payload = r.json()
        assert payload["prev"] == v2 and payload["v"] == v2 + 1
        assert any("streamed-inline" in str(sp) for _, specs in payload["sync"] for sp in specs)


if __name__ == "__main__":
    web_mod = load_web_module()
    test_browser_apply_part(web_mod)
    test_server_partial_and_recovery(web_mod)
    print("web_partial: ok")

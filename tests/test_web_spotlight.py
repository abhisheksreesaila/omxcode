"""A Spotlight (mojoui.overlays) on the web: the web host's own HTML for one, its script and its style, in Chromium.

    pixi run python tests/test_web_spotlight.py

What's lit can be pressed and what's dark can't; the card is beside the lit view and covers none of it when there's room;
on a phone it sits along the bottom edge and the lit view is scrolled clear of it; a connector carries its words; the
keyboard starts on the card's main button, not on someone typing; a stop that leaves takes its dark with it; a lit tag that
isn't on the page is no hole. (Escape goes through the page's menus script: docs/goals/62/story.py presses it in the app.) Prints "web_spotlight: ok"."""

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "mojoui/hosts"), str(ROOT / "tests"), str(ROOT / "scripts")]
import drive  # noqa: E402
import web  # noqa: E402
from fasthtml.common import to_xml  # noqa: E402
from test_web_mid_rebuild_click import _node  # noqa: E402


class Screen:
    """What render_node reads of a session: its nodes and the shape's version."""

    def __init__(self, nodes):
        self.nodes, self.shape, self.h, self.mod = nodes, 1, 0, None


def spotlight(lit, words, wires=(), keep=()):
    card = dict(_node(web.POPOVER, text=lit[0] if lit else "", msg2=9, options=[f"lit:{t}" for t in lit] + [f"keep:{t}" for t in keep] + [f"wire:{w}" for w in wires], children=[1]), style=1, w=320, hint=words)
    nodes = [card, _node(web.VSTACK, children=[2, 3]), _node(web.TEXT, text=words), dict(_node(web.BUTTON, text="Next", name="next", msg=1), style=1)]
    return to_xml(web.render(Screen(nodes), 0, "s"))


PAGE = """<!doctype html><html><body style="margin:0"><style>%s</style><div id="mojoui-root">
<button data-tag="rail" style="position:absolute;left:0;top:0;width:100%%;height:48px">rail</button>
<div class="menu" style="position:absolute;right:0;top:60px"><button class="menu-title" data-tag="menu">File</button></div>
<div id="scroll" style="position:absolute;left:0;right:0;top:48px;bottom:0;overflow:auto"><div style="position:relative;height:2400px">
%s</div></div><div id="at"></div></div><script>window.htmx = {}; window.hits = [];
document.addEventListener('click', e => { const t = e.target.closest('[data-tag]'); if (t) hits.push(t.dataset.tag); });
window.show = html => { document.getElementById('at').innerHTML = html; mojouiSpotlight.wake(); };</script><script>%s</script></body></html>"""
WIDE = [("table", 20, 20, 560, 500), ("video", 640, 20, 400, 220), ("log", 640, 320, 400, 200), ("far", 20, 1600, 400, 200)]
PHONE = [("table", 10, 10, 360, 300), ("video", 10, 330, 360, 260), ("log", 10, 900, 360, 260), ("far", 10, 1600, 360, 200)]


def build(views):
    buttons = "".join(f'<button data-tag="{t}" style="position:absolute;left:{x}px;top:{y}px;width:{w}px;height:{h}px">{t}</button>' for t, x, y, w, h in views)
    static = ROOT / "mojoui/hosts/static"
    return PAGE % ((static / "mojoui.css").read_text(), buttons + '<input id="typing" style="position:absolute;left:20px;top:1200px">', (static / "mojoui-spotlight.js").read_text())


BOX = "s => { const r = document.querySelector(s).getBoundingClientRect(); return {l: r.left, t: r.top, r: r.right, b: r.bottom}; }"


def meets(a, b):
    return min(a["r"], b["r"]) - max(a["l"], b["l"]) > 1 and min(a["b"], b["b"]) - max(a["t"], b["t"]) > 1


def main():
    from playwright.sync_api import sync_playwright

    with sync_playwright() as p:
        b = p.chromium.launch(executable_path=drive.CHROMIUM, headless=True)
        errors = []

        def open_page(w, h, views):
            page = b.new_page(viewport={"width": w, "height": h})
            page.on("pageerror", lambda e: errors.append(str(e)))
            page.set_content(build(views))
            return page

        def show(page, html):
            page.evaluate("h => show(h)", html)
            page.wait_for_timeout(1000)

        def press(page, tag):  # a real click in the middle of the view, wherever it lands
            page.evaluate("hits.length = 0")
            r = page.evaluate(BOX, f"[data-tag={tag}]")
            page.mouse.click((r["l"] + r["r"]) / 2, (r["t"] + r["b"]) / 2)
            return page.evaluate("hits")

        page = open_page(1280, 800, WIDE)
        assert press(page, "log") == ["log"] and page.locator("#mojoui-veil").count() == 0  # (no stop: nothing is dark)
        # a lit view and the kept rail take clicks, the dark ones don't; the card covers none of the lit view
        show(page, spotlight(["table"], "The runs", keep=["rail"]))
        assert press(page, "table") == ["table"], page.evaluate("hits")
        assert press(page, "rail") == ["rail"]
        assert press(page, "video") == [], page.evaluate("hits")
        assert not meets(page.evaluate(BOX, ".spotlight"), page.evaluate(BOX, "[data-tag=table]"))
        assert page.get_attribute(".spotlight", "role") == "dialog" and page.get_attribute(".spotlight", "aria-label") == "The runs"
        # the next stop: the light moves, its words are on the connector, a tag nobody has is no hole, the keyboard is on Next
        page.evaluate("document.activeElement && document.activeElement.blur()")
        show(page, spotlight(["video", "log", "nobody"], "Joined", wires=["video>log:time", "log>nobody:lost"]))
        assert len(page.evaluate("mojouiSpotlight.at().holes")) == 2
        assert page.evaluate("[...document.querySelectorAll('#mojoui-veil .wires text')].map(t => t.textContent)") == ["time"]
        assert page.evaluate("document.activeElement.textContent.trim()") == "Next"
        assert press(page, "table") == [] and press(page, "log") == ["log"]
        for tag in ("video", "log"):
            assert not meets(page.evaluate(BOX, ".spotlight"), page.evaluate(BOX, f"[data-tag={tag}]")), tag
        # Tab reaches the lit views and the card, never what's dark; right after the stop too (the card doesn't grab it back)
        for wait in (0, 1700):
            show(page, spotlight(["video"], f"Tab {wait}", keep=["rail"]))
            page.wait_for_timeout(wait)
            at = []
            for key in ["Tab"] * 6 + ["Shift+Tab"] * 12:
                page.keyboard.press(key)
                at.append(page.evaluate("(a => a === document.body ? '' : a.dataset.tag || a.textContent.trim())(document.activeElement)"))
            assert set(at) == {"rail", "video", "next"}, at
        # a video playing swaps its readouts ten times a second: a still stop draws nothing for them
        drawn = page.evaluate("""async () => { let n = 0; const o = new MutationObserver(m => n += m.length);
            o.observe(document.getElementById('mojoui-veil'), {subtree: true, childList: true, attributes: true});
            for (let i = 0; i < 10; i++) { mojouiSpotlight.wake(); await new Promise(r => setTimeout(r, 100)); } o.disconnect(); return n; }""")
        assert drawn == 0, drawn
        # a frame that comes late (a busy page, a tab in the background) still ends the glide where the light belongs
        show(page, spotlight(["table"], "Before the stall"))
        page.evaluate("""() => { const raf = window.requestAnimationFrame; let n = 0;
            window.requestAnimationFrame = f => n++ === 0 ? raf(f) : setTimeout(() => raf(f), 700); }""")
        page.evaluate("h => show(h)", spotlight(["video", "log"], "After it", wires=["video>log:time"]))
        page.wait_for_timeout(2500)
        holes, v = page.evaluate("mojouiSpotlight.at().holes"), page.evaluate(BOX, "[data-tag=video]")
        assert len(holes) == 2 and abs(holes[0]["l"] - (v["l"] - 4)) < 1.5, (holes, v)
        assert page.evaluate("document.querySelectorAll('#mojoui-veil .wires text').length") == 1
        page.reload()
        page.set_content(build(WIDE))
        # below the fold: brought on screen
        show(page, spotlight(["far"], "Further down"))
        r = page.evaluate(BOX, "[data-tag=far]")
        assert r["t"] >= 48 and r["b"] <= 800 and press(page, "far") == ["far"], r
        # someone typing keeps the keyboard
        page.evaluate("document.getElementById('typing').focus()")
        show(page, spotlight(["table"], "While typing"))
        assert page.evaluate("document.activeElement.id") == "typing"
        # nothing lit: a welcome in the middle; then it leaves, and so does the dark
        show(page, spotlight([], "Welcome"))
        c = page.evaluate(BOX, ".spotlight")
        assert abs((c["l"] + c["r"]) / 2 - 640) < 2 and press(page, "table") == []
        show(page, "")
        assert page.locator("#mojoui-veil").count() == 0 and press(page, "table") == ["table"]

        # a phone: the card along the bottom edge, what's lit scrolled above it
        page = open_page(390, 844, PHONE)
        for tag in ("table", "log"):
            show(page, spotlight([tag], "On a phone", keep=["rail"]))
            c, r = page.evaluate(BOX, ".spotlight"), page.evaluate(BOX, f"[data-tag={tag}]")
            assert 830 <= c["b"] <= 844 and c["l"] >= 0 and c["r"] <= 390, c
            assert r["t"] >= 48 and not meets(c, r) and press(page, tag) == [tag], (c, r)

        # calm: with reduced motion the light is where it belongs at once
        page = open_page(1280, 800, WIDE)
        page.emulate_media(reduced_motion="reduce")
        show(page, spotlight(["table"], "One"))
        page.evaluate("h => show(h)", spotlight(["video"], "Two"))
        page.wait_for_timeout(60)
        hole, r = page.evaluate("mojouiSpotlight.at().holes[0]"), page.evaluate(BOX, "[data-tag=video]")
        assert abs(hole["l"] - (r["l"] - 4)) < 1.5 and abs(hole["r"] - (r["r"] + 4)) < 1.5, (hole, r)
        assert not errors, errors
        b.close()
    print("web_spotlight: ok")


if __name__ == "__main__":
    main()

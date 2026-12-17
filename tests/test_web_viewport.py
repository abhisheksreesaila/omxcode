"""On a phone the web host tells the app the screen's size, whatever the page's content is (D-547).

    pixi run python tests/test_web_viewport.py [module_dir] [web.py]   # default build/console/web, mojoui/hosts/web.py

A phone browser widens the layout viewport (innerWidth, innerHeight) to fit content wider than the screen. The app's first
page is laid out before the page has told it the window's size, so on a 390 pt phone it can be wider than the screen;
under load the page measured itself in that moment, told the app 780x1688, and the app's 780-wide layout kept the page
that wide (the keys shot at 390 came out a desktop layout, 85 % equal).

And a whole screen built before the app knew the size can arrive after the resize's answer (they travel on two
connections): it covered the right layout with the old one (omxplorer's tour ran 140 px off a 1280 px laptop's screen,
10 visits of 10). Each screen says the size it was built for (data-win); the page asks again for one built for another.

How: the real host and app (the console, its daemon unreachable) in Chromium as a 390x844 phone; a view
780 px wide is added to the page and the window says it resized: the size the page posts (/resize) stays 390x844. Prints
"web_viewport: ok".
"""

import os
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))


def main():
    import drive
    from playwright.sync_api import sync_playwright
    module_dir = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build" / "console" / "web").resolve()
    web_py = Path(sys.argv[2] if len(sys.argv) > 2 else ROOT / "mojoui" / "hosts" / "web.py").resolve()
    port = drive.free_port()
    env = dict(os.environ, MXC_URL="http://127.0.0.1:9")  # (the console's daemon: nothing listens there)
    web = subprocess.Popen([sys.executable, str(web_py), str(module_dir), str(port)], cwd=ROOT, env=env,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    sizes = []
    try:
        for _ in range(300):
            try:
                urllib.request.urlopen(f"http://127.0.0.1:{port}/static/htmx.min.js", timeout=1)
                break
            except OSError:
                time.sleep(0.1)
        with sync_playwright() as p:
            b = p.chromium.launch(executable_path=drive.CHROMIUM, headless=True)
            ctx = b.new_context(viewport={"width": 390, "height": 844}, is_mobile=True, has_touch=True, device_scale_factor=1)
            page = ctx.new_page()
            page.on("request", lambda r: sizes.append(r.post_data) if "/resize/" in r.url else None)
            page.goto(f"http://127.0.0.1:{port}/", wait_until="load")
            page.wait_for_timeout(1000)
            page.evaluate("""() => { const v = document.createElement('div'); v.style.cssText = 'width: 780px; height: 10px';
                document.body.append(v); dispatchEvent(new Event('resize')); }""")
            page.wait_for_timeout(1000)
            inner = page.evaluate("[innerWidth, innerHeight]")
            fulls = []
            page.on("request", lambda r: fulls.append(r.post_data) if "/pending/" in r.url and "full=1" in (r.post_data or "") else None)
            page.evaluate("""() => { window.lateScreen = win => { const old = document.getElementById('mojoui-root').cloneNode(true);  // (a late one: built before any size)
                old.querySelector('#mojoui-v').setAttribute('value', document.getElementById('mojoui-v').value);
                old.dataset.win = win; old.setAttribute('hx-swap-oob', 'true');
                htmx.swap(document.body, old.outerHTML, { swapStyle: 'none' }); }; lateScreen(''); }""")
            page.wait_for_timeout(1500)
            win = page.evaluate("document.getElementById('mojoui-root').dataset.win")
            first = len(fulls)
            # a resize still on its way to the server: a late screen then waits for it (asking now would only get the old size)
            held = []
            page.route("**/resize/**", lambda r: held.append(r))
            page.set_viewport_size({"width": 400, "height": 800})
            page.wait_for_timeout(500)
            page.evaluate("lateScreen('390x844')")
            page.wait_for_timeout(800)
            early = len(fulls) - first
            for r in held:
                r.continue_()
            page.wait_for_timeout(100)
            page.unroute("**/resize/**")
            page.wait_for_timeout(1500)
            after = len(fulls) - first
            win2 = page.evaluate("document.getElementById('mojoui-root').dataset.win")
            # many late screens use up the tries: the next resize starts them afresh
            page.route("**/pending/**", lambda r: r.abort() if "full=1" in (r.request.post_data or "") else r.continue_())
            for _ in range(8):
                page.evaluate("lateScreen('1x1')")
                page.wait_for_timeout(80)
            page.unroute("**/pending/**")
            page.set_viewport_size({"width": 410, "height": 820})
            page.wait_for_timeout(1000)
            page.evaluate("lateScreen('1x1')")
            page.wait_for_timeout(1500)
            win3 = page.evaluate("document.getElementById('mojoui-root').dataset.win")
            b.close()
    finally:
        web.terminate()
        try:
            web.wait(timeout=10)
        except subprocess.TimeoutExpired:
            web.kill()
            web.wait(timeout=10)
    problems = []
    if not sizes:
        problems.append("the page never posted its size")
    elif any(s != "w=390&h=844" for s in sizes[:-2]):  # (the last two: the test's own new sizes)
        problems.append(f"the page posted {sizes} for a 390x844 phone (innerWidth, innerHeight {inner})")
    if len(sizes) < 2 and inner != [390, 844]:
        problems.append(f"after the wide view the page reads its window as {inner}")
    if early or after != 1 or win2 != "400x800":
        problems.append(f"a late screen during a resize: {early} whole screens asked before it ended (0 expected), {after} in all (1), built for {win2!r}")
    if win3 != "410x820":
        problems.append(f"after its tries were spent, a new size doesn't recover: the screen is built for {win3!r}")
    if first != 1 or win != "390x844":
        problems.append(f"after a late screen built for no size the page asked for {first} whole screens (1 expected) and shows one built for {win!r}")
    if problems:
        sys.exit("web_viewport: " + "; ".join(problems))
    print(f"web_viewport: ok (posted {sizes}; the window read {inner} with a 780 px view in it)")


if __name__ == "__main__":
    main()

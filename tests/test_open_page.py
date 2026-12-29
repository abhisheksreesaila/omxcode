"""The page an "Open in omxplorer" badge leads to (docs/open/index.html, robotics round 2, Z1), in headless Chromium: the names it takes
and the link it makes are the app's own (tests/test_applink.mojo's cases), a stranger's words never become markup, and it fits a phone.
  pixi run python tests/test_open_page.py [shots]"""
import sys
from pathlib import Path
from urllib.parse import quote
from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parent.parent
SHOTS = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "build/z1/shots")
SHOTS.mkdir(parents=True, exist_ok=True)
PAGE = (ROOT / "docs/open/index.html").as_uri()
TAKEN = {"hf=lerobot/droid_1.0.1": "omxplorer://open?hf=lerobot/droid_1.0.1", "hf=a%2Fb": "omxplorer://open?hf=a/b", "hf=a-b/C_d.e&episode=18124": "omxplorer://open?hf=a-b/C_d.e&episode=18124",
         "hf=a/b&episode=1x": "omxplorer://open?hf=a/b", "hf=a/b&path=/etc": "omxplorer://open?hf=a/b"}
REFUSED = ["", "a", "a/", "/b", "a/b/", "a/b/c", "../../x", "a/..", "a/.b", "a/b.", "a/b-", "a/b--c", "-a/b", "a/b\r\n", "a/b\n", "a/b ", "a/b@main", "a/b#x", "a/b&x=1", "javascript:alert(1)", "javascript:/x", "file:///etc",
           "<img src=x onerror=alert(1)>/b", "a/ｂ", "a/" + "b" * 97, 'a/b"onclick="x']

with sync_playwright() as pw:
    browser = pw.chromium.launch(args=["--disable-gpu"])
    page = browser.new_page(viewport={"width": 1280, "height": 800})
    errors = []
    page.on("pageerror", lambda e: errors.append(str(e)))
    page.on("dialog", lambda d: (errors.append("dialog " + d.message), d.dismiss()))
    page.route("https://**", lambda r: r.abort())  # (no network: its fonts fall back)

    def go(query):
        page.goto(PAGE + query, wait_until="domcontentloaded")

    for q, link in TAKEN.items():
        go("?" + q)
        assert page.get_by_role("link", name="Open in omxplorer").get_attribute("href") == link, (q, link)
        name = link.split("hf=")[1].split("&")[0]
        assert page.locator("h1:visible").inner_text() == "Open " + name and page.locator("#command").inner_text() == "omxplorer hf://" + name
        assert page.locator("#badge").text_content() == f"[![Open in omxplorer](https://omxlabs.tech/open/badge.svg)](https://omxlabs.tech/open/?hf={name})"
    print("taken: ok", len(TAKEN))
    for r in REFUSED:
        go("?hf=" + quote(r, safe=""))
        assert page.locator("h1:visible").inner_text() == "That isn’t a dataset’s name." and not page.locator("#found").is_visible(), repr(r)
        assert page.locator("#open").get_attribute("href") is None and page.locator("img").count() == 1, repr(r)
    go("?hf=a/b&hf=c/d")
    assert not page.locator("#found").is_visible(), "two names"
    print("refused: ok", len(REFUSED) + 1)
    for typed in ["lerobot/droid_100", " hf://lerobot/droid_100 ", "https://huggingface.co/datasets/lerobot/droid_100/tree/main/meta", "huggingface.co/datasets/lerobot/droid_100?x=1"]:
        go("")
        assert page.locator("h1:visible").inner_text() == "Which dataset?"
        page.get_by_label("Dataset").fill(typed)
        page.get_by_role("button", name="Show it").click()
        page.wait_for_function("document.querySelector('#open').href === 'omxplorer://open?hf=lerobot/droid_100'")
    print("typed: ok")
    assert page.locator(".download").get_attribute("href") == "https://github.com/abhisheksreesaila/omxcode/releases/download/linux-app/omxplorer-linux-x86_64.tar.gz"
    for width, height, shot in ((1280, 800, "page-desktop"), (390, 844, "page-phone")):
        page.set_viewport_size({"width": width, "height": height})
        go("?hf=lerobot/droid_1.0.1")
        page.locator("summary").click()
        assert page.evaluate("document.documentElement.scrollWidth") <= width, "wider than the window"
        page.screenshot(path=SHOTS / f"{shot}.png", full_page=True)
    plain = browser.new_context(java_script_enabled=False).new_page()  # (no script: the name can't be read, the download still can be had)
    plain.route("https://**", lambda r: r.abort())
    plain.goto(PAGE + "?hf=lerobot/droid_1.0.1", wait_until="domcontentloaded")
    link = plain.locator("noscript a:visible")
    assert link.count() == 1 and link.get_attribute("href") == page.locator(".download").get_attribute("href"), "no download without a script"
    print("no script: ok")
    assert not errors, errors
    browser.close()
print("open page: ok")

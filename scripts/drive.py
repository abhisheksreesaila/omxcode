"""Drive a mojoui web app in headless Chromium with the same steps as the GTK test mode.

  pixi run python scripts/drive.py build/gallery/web "type:Your name=Ada;toggle:Notifications"

Starts mojoui/hosts/web.py on a free port, performs each step on the real page
(clicks, typing, Return, ticking, choosing, sliding), then prints every control's
state as the browser reports it (LABEL/BUTTON/FIELD/TOGGLE/DROPDOWN/SLIDER/PROGRESS).
"""

import json
import re
import socket
import os
import subprocess
import sys
import threading
import time
import urllib.request
from pathlib import Path
from types import SimpleNamespace

ROOT = Path(__file__).resolve().parent.parent
CHROMIUM = "/usr/bin/chromium" if os.path.exists("/usr/bin/chromium") else None  # (None: Playwright's own Chromium, e.g. on the Colab VM: D-10611)
if sys.platform == "darwin" and os.path.exists("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"):
    CHROMIUM = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"  # (the Mac's installed Chrome: no browser download; goal 106 C6)

DUMP = """() => { const mojouiRect = e => {  // (a view whose parts join its row, display: contents, has no box: its parts' union is)
  if (getComputedStyle(e).display !== 'contents') return e.getBoundingClientRect();
  const rs = [...e.children].map(c => c.getBoundingClientRect()).filter(b => b.width || b.height);
  if (!rs.length) return e.getBoundingClientRect();
  const x = Math.min(...rs.map(b => b.left)), y = Math.min(...rs.map(b => b.top));
  return { x, y, width: Math.max(...rs.map(b => b.right)) - x, height: Math.max(...rs.map(b => b.bottom)) - y }; };
  return [...document.querySelectorAll('#mojoui-root [data-kind], #mojoui-overlay [data-kind]')].map(e => {
  const k = e.dataset.kind;
  if (k === 'label') { const tone = ['warn', 'good', 'strong', 'accent'].find(t => e.classList.contains('tone-' + t));
    return 'LABEL: ' + e.textContent + (tone ? String.fromCharCode(10) + 'TONE: ' + e.textContent + ' = ' + tone : ''); }
  if (k === 'button') return 'BUTTON: ' + e.textContent.trim() + (e.dataset.tip ? String.fromCharCode(10) + 'TIP: ' + e.textContent.trim() + ' = ' + e.dataset.tip : '');
  if (k === 'dialog') return 'DIALOG: ' + e.dataset.title;
  if (k === 'toast') return 'TOAST: ' + e.dataset.title + (e.dataset.action ? ' | ' + e.dataset.action : '');
  if (k === 'popover') return 'POPOVER: ' + e.dataset.title;
  if (k === 'field') return 'FIELD: ' + (e.type === 'password' ? '(secret, ' + e.value.length + ' characters, masked)' : e.value);
  if (k === 'toggle') return (e.dataset.check ? 'CHECK: ' : 'TOGGLE: ') + e.querySelector('span').textContent + (e.querySelector('input').checked ? '=on' : '=off');
  if (k === 'dropdown') return 'DROPDOWN: ' + e.options[e.selectedIndex].text;
  if (k === 'slider') return 'SLIDER: ' + e.value;
  if (k === 'progress') return 'PROGRESS: ' + e.value;
  if (k === 'image') return 'IMAGE: ' + e.naturalWidth + 'x' + e.naturalHeight;
  const picked = () => { const i = e.querySelector('input:checked'); return i ? i.nextElementSibling.textContent : ''; };
  if (k === 'segmented') return 'SEGMENTED: ' + picked();
  if (k === 'tabs') return 'TABS: ' + picked();
  if (k === 'radio') return 'RADIO: ' + picked();
  if (k === 'textarea') return 'TEXTAREA: ' + e.value.split(String.fromCharCode(10)).join(String.fromCharCode(92) + 'n');
  if (k === 'menubar' || k === 'item') return '';
  if (k === 'webcomponent') return 'WIDGET: ' + e.dataset.widget + '#' + e.dataset.widgetId + ': ' + (window.mojoui && window.mojoui.describe ? window.mojoui.describe(e) : 'no host script');
  if (k === 'paragraph') return 'PARAGRAPH: ' + e.textContent + ' (' + e.querySelectorAll('[data-kind=run]').length + ' runs, ' + e.querySelectorAll('a[data-kind=run]').length + ' links, ' + e.children.length + ' elements)' + String.fromCharCode(10) + 'LABEL: ' + e.textContent;
  if (k === 'run') return e.parentElement && e.parentElement.children.length > 1 ? 'LABEL: ' + e.textContent : '';  // (a paragraph's runs when it has several: its words whole first, as GTK reports them)
  if (k === 'menu') { const items = box => [...box.children].map(c => {
      if (c.dataset.sep) return '\u2014';
      if (c.dataset.label) return '[' + c.textContent + ']';
      if (c.classList.contains('menu')) { const h = c.querySelector(':scope > .mi'); return h.dataset.title + ' \u25b8 (' + items(c.querySelector(':scope > .menu-items')).join(', ') + ')'; }
      return c.dataset.title + (c.dataset.shortcut ? ' (' + c.dataset.shortcut + ')' : '') + (c.dataset.checked ? ' \u2713' : '') + (c.disabled ? ' (off)' : ''); });
    return 'MENU: ' + e.dataset.title + ': ' + items(e.querySelector(':scope > .menu-items')).join(', '); }
  if (k === 'alert') return 'ALERT: ' + e.querySelector('h3').textContent + ' | ' + e.querySelector('p').textContent + ' | '
    + [...e.querySelectorAll('button')].map(b => b.textContent).join(', ');
  if (k === 'nav') return 'NAV: ' + e.querySelector('h2').textContent + (e.dataset.back === '1' ? ' (back)' : '');
  if (k === 'date') return 'DATE: ' + e.value;
  if (k === 'board') { const list = getComputedStyle(e).display === 'flex';
    const sc = e.parentElement, objs = [...e.querySelectorAll(":scope > .object")];
    const seen = objs.filter(o => o.offsetTop >= sc.scrollTop - 1 && o.offsetTop + 44 <= sc.scrollTop + sc.clientHeight + 1
      && o.offsetLeft >= sc.scrollLeft - 1 && o.offsetLeft + 44 <= sc.scrollLeft + sc.clientWidth + 1).map(o => o.dataset.tag).sort();
    return ['LAYOUT: ' + (list ? 'list' : 'board')].concat(list ? [] : objs.map(o =>
      'BOARD: ' + o.dataset.tag + ' at ' + o.dataset.x + ',' + o.dataset.y + ' ' + o.dataset.w + 'x' + o.dataset.h))
      .concat(list ? [] : ['INVIEW: ' + seen.join(', ')]).join(String.fromCharCode(10)); }
  if (k === 'object') return '';
  if (k === 'table') return 'TABLE: ' + (e.dataset.tag || '') + ' ' + e.dataset.rows + ' rows, ' + e.dataset.columns + ' columns, ' + e.dataset.selected + ' selected';
  if (k === 'route') return 'ROUTE: ' + e.dataset.route;
  if (k === 'icon') return 'ICON: ' + (e.querySelector('svg') ? e.dataset.icon : '?');
  if (k === 'grid') return 'GRID: ' + e.dataset.columns + ' columns, ' + e.children.length + ' items';
  if (k === 'canvas') { const cv = e.querySelector('canvas'), r = e.getBoundingClientRect(), st = e.mojoui;
    let colours = 0, painted = 0;
    if (cv.width > 0) { const d = cv.getContext('2d').getImageData(0, 0, cv.width, cv.height).data, seen = new Map();
      const step = Math.max(1, Math.floor(d.length / 4 / 20000)), sample = [];
      for (let i = 0; i < d.length / 4; i += step) { const c = (d[4 * i] << 16) | (d[4 * i + 1] << 8) | d[4 * i + 2]; sample.push(c); seen.set(c, (seen.get(c) || 0) + 1); }
      colours = seen.size;
      let bg = 0, best = 0; seen.forEach((n, c) => { if (n > best) { best = n; bg = c; } });  // the background: the most common colour
      const far = c => Math.abs((c >> 16 & 255) - (bg >> 16 & 255)) + Math.abs((c >> 8 & 255) - (bg >> 8 & 255)) + Math.abs((c & 255) - (bg & 255)) > 30;
      painted = Math.floor(100 * sample.filter(far).length / sample.length); }
    return 'CANVAS: ' + Math.round(r.width) + 'x' + Math.round(r.height) + ' pt ' + cv.width + 'x' + cv.height + ' px scale '
      + (window.devicePixelRatio || 1).toFixed(1) + ' colours ' + colours + ' draws ' + (st ? st.count : 0) + ' painted ' + painted
      + (e.dataset.tip ? String.fromCharCode(10) + 'TIP: ' + e.dataset.tag + ' = ' + e.dataset.tip : ''); }
  if (k === 'list') { const r0 = e.querySelector('[data-row="0"]');
    return 'LIST: ' + e.querySelector('.rows').dataset.count + ' rows' + String.fromCharCode(10) + 'LISTROWS: ' + e.querySelectorAll('.row').length
      + (r0 ? String.fromCharCode(10) + 'LISTROW: ' + r0.textContent : ''); }
}).filter(Boolean).concat([...document.querySelectorAll('.scroll[data-pin="1"]')].map(e =>
  'PINNED: ' + (e.dataset.tag || '?') + (e.scrollHeight - e.scrollTop - e.clientHeight <= 4 ? ' at end' : ' not at end'))).concat([...document.querySelectorAll('[data-tag]')].map(e => {
  const r = mojouiRect(e);
  return 'BOX: ' + e.dataset.tag + ' ' + [r.x, r.y, r.width, r.height].map(v => v.toFixed(1)).join(' ');
})).concat([...document.querySelectorAll('[data-kind=button], label.picker')].map(b => {
  const t = b.parentElement && b.parentElement.closest('[data-tag]'), r = b.getBoundingClientRect();
  return t && r.width > 0 ? 'BOX: ' + t.dataset.tag + '/' + (b.title || b.textContent.trim()) + ' ' + [r.x, r.y, r.width, r.height].map(v => v.toFixed(1)).join(' ') : '';
}).filter(Boolean)).concat(window.mojouiClip !== undefined ? ['CLIPBOARD: ' + window.mojouiClip.split(String.fromCharCode(9)).join(String.fromCharCode(92) + 't').split(String.fromCharCode(10)).join(String.fromCharCode(92) + 'n')] : []).concat([...document.body.classList].filter(c => c !== 'skin').map(c => 'DESIGN: ' + c)).concat(
  document.body.classList.contains('skin') && document.fonts.check('13px Inter') && document.fonts.check('13px "JetBrains Mono"') ? ["FONT: Inter, JetBrains Mono (the app's own)"] : []
).concat(['PAGE: ' + document.documentElement.scrollWidth + 'x' + document.documentElement.scrollHeight
  + ' in ' + innerWidth + 'x' + innerHeight]).join(String.fromCharCode(10)); }"""


# The host's own log lines the checks read, forwarded from the server's output to the run's (goal 41 M1): the watchdog's
# SLOW:, shared data, links and peeks, lanes, jobs, the player's and cursor's clocks, frame gaps. (Not every ^[A-Z]+:
# line: uvicorn's INFO: and TRACE: would drown them.)
HOST_LINE = re.compile(r"^(SHARED|SLOW|LINK|PEEK|LANE|JOB|PLAYER|CURSOR|GAPS|A11Y|A11Y UNNAMED|ASK"
                       + "".join("|" + re.escape(p) for p in os.environ.get("DRIVE_LINES", "").split(",") if p) + r"): ")
# (DRIVE_LINES=PHONECHECK,…: an app's own log prefixes forwarded too, goal 84; ASK: the system asks, as GTK prints them)


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def exact(text):
    return re.compile("^" + re.escape(text) + "$")


def canvas_at(page, k):
    """A canvas by number (counting the content's canvases: the island, window chrome, is left out) or by its tag."""
    if not k.isdigit():
        return page.locator(f"[data-kind=canvas][data-tag={k}]").first
    return page.locator("[data-kind=canvas]:not([data-tag=island])").nth(int(k))


CANVASES_DRAWN = """() => [...document.querySelectorAll('[data-kind=canvas]')].every(div => {
  const st = div.mojoui, m = document.getElementById('n' + div.dataset.node + '-meta');
  if (!st || !m) return false;
  if (m.dataset.frames !== '0') return st.count > 0;  // playing: frames keep coming
  const ev = window.mojouiEvents;
  return !st.busy && !(ev && (ev.sending || ev.queue.length)) && !st.updating && !st.again && !st.timer && !(window.mojouiPendingBusy && window.mojouiPendingBusy()) && String(st.drawn) === m.dataset.version;
})"""


def catch_up(page, sid):
    """The page takes the screen the server holds now (what a frame or a job changed meanwhile), then settles: a press
    that follows names today's nodes."""
    for _ in range(3):
        page.evaluate("async (sid) => { await htmx.ajax('POST', `/pending/${sid}`, { values: { v: document.getElementById('mojoui-v').value }, swap: 'none', source: window.mojouiLane('drive') }); }", sid)
        settle(page)


def visible_middle(obj, down=0.5):
    """The middle of the part of a Board object that shows in its board's scroller (`down`: how far down it, 0–1)."""
    tb = obj.bounding_box()
    sc = obj.evaluate("o => { const b = o.closest('.board-scroll').getBoundingClientRect(); return { x: b.x, y: b.y, width: b.width, height: b.height }; }")
    vx0, vy0 = max(tb["x"], sc["x"]), max(tb["y"], sc["y"])
    vx1, vy1 = min(tb["x"] + tb["width"], sc["x"] + sc["width"]), min(tb["y"] + tb["height"], sc["y"] + sc["height"])
    return (vx0 + vx1) / 2, vy0 + (vy1 - vy0) * down


def card_object(page, title):
    """The Board object whose card is titled `title` (its first headline, as mojoui/regions.mojo names cards)."""
    objs = page.locator("[data-kind=object]")
    for i in range(objs.count()):
        h = objs.nth(i).locator(".text.headline").first
        if h.count() and h.text_content().strip() == title:
            return objs.nth(i)
    raise ValueError(f"no card {title}")


def settle(page):
    """Wait for HTMX's delayed triggers to fire and its requests to finish, and for every
    canvas to show its current version."""
    page.wait_for_timeout(250)
    page.wait_for_function("() => !document.querySelector('.htmx-request')", timeout=10000)
    page.wait_for_function("() => [...document.images].every(i => i.complete)", timeout=10000)
    page.wait_for_function(CANVASES_DRAWN, timeout=20000)
    page.wait_for_function("() => !(window.mojoui && window.mojoui.widgetBusy && window.mojoui.widgetBusy()) && !document.querySelector('.htmx-request')", timeout=10000)
    page.wait_for_timeout(50)


def step(page, s):
    verb, _, rest = s.partition(":")
    if verb == "say":  # say:TAG: what the view tagged TAG says now (its tooltip: a drawn view's words; else its words, as GTK's step), mid-run
        el = page.locator(f'[data-tag="{rest}"]').first
        if not el.count():
            return f"TEST: nothing tagged {rest}"
        return f"SAYS: {rest} = " + (el.get_attribute("data-tip") or el.inner_text().strip())
    if verb == "words":  # words:TAG: the words every text inside the view tagged TAG shows, in order (`WORDS: TAG = a | b`), as GTK's step
        el = page.locator(f'[data-tag="{rest}"]').first
        if not el.count():
            return f"TEST: nothing tagged {rest}"
        said = el.evaluate("e => [...e.querySelectorAll('[data-kind=label],[data-kind=paragraph]')].map(x => x.textContent.trim()).filter(t => t)")
        return f"WORDS: {rest} = " + " | ".join(said)
    if verb == "hold" and not page.locator("[data-kind=button]").filter(has_text=exact(rest.partition("=")[0])).count():
        # hold:<card>=ms: a press on the Board card titled <card> (its headline), held still that long and left pressed
        # (release: lets go), as GTK's step does
        title, _, ms = rest.partition("=")
        obj = card_object(page, title)
        obj.evaluate("o => o.scrollIntoView({ block: 'nearest' })")  # (as a person would: the card in view)
        catch_up(page, obj.evaluate("o => o.closest('[data-kind=board]').dataset.sid"))
        x, y = visible_middle(card_object(page, title))
        page.mouse.move(x, y)
        page.mouse.down()
        page.wait_for_timeout(int(ms or 500))
        return ""
    if verb == "release":  # release: lets go of what hold: pressed
        page.mouse.up()
        page.wait_for_timeout(50)
        return ""
    if verb == "timelink":  # timelink:<card>.<column>=<video>@<seconds>: that column dragged onto the video, the panel's offset set, Link
        what, _, seconds = rest.partition("@")
        for sub in ("linkdrag:" + what, "enter:seconds=" + seconds, "tap:Link"):
            step(page, sub)
            settle(page)
        return ""
    if verb == "linkdrag":  # linkdrag:<card>.<column>=<card>: the column's header (App.spot) dragged onto the other card with the mouse
        src, _, target = rest.partition("=")
        card, _, column = src.rpartition(".")
        canvas = card_object(page, card).locator("[data-kind=canvas]").first
        node, sid = canvas.get_attribute("data-node"), canvas.get_attribute("data-sid")
        at = page.evaluate("async ([sid, n, name]) => (await fetch(`/spot/${sid}/${n}?name=${encodeURIComponent(name)}`)).text()", [sid, node, column])
        sx, sy = (float(v) for v in at.strip('"').split(","))
        if sx < 0:
            raise ValueError(f"no column {column} in {card}")
        canvas.evaluate("e => e.scrollIntoView({ block: 'nearest' })")  # (as a person would: the header in view first)
        catch_up(page, sid)  # (a press sent while the server holds a newer screen is answered with that screen, not acted on)
        cb = canvas.bounding_box()
        x0, y0 = cb["x"] + sx, cb["y"] + sy
        x1, y1 = visible_middle(card_object(page, target), 0.4)  # (the part of the target in view: where a hand drops it)
        page.mouse.move(x0, y0)
        page.mouse.down()
        for k in range(1, 9):
            page.mouse.move(x0 + (x1 - x0) * k / 8, y0 + (y1 - y0) * k / 8)
            page.wait_for_timeout(80)
        page.wait_for_timeout(300)
        page.mouse.up()
        return ""
    if verb == "hold":  # hold:Title=ms: the button pressed and held that long, then its transform read (HOLD: title transform)
        title, _, ms = rest.partition("=")
        box = page.locator("[data-kind=button]").filter(has_text=exact(title)).first.bounding_box()
        page.mouse.move(box["x"] + box["width"] / 2, box["y"] + box["height"] / 2)
        page.mouse.down()
        page.wait_for_timeout(int(ms or 500))
        held = page.evaluate("(t) => { const b = [...document.querySelectorAll('[data-kind=button]')].find(e => e.textContent.trim() === t); return b ? getComputedStyle(b).transform : 'none'; }", title)
        page.mouse.up()
        return f"HOLD: {title} {held}"
    if verb == "click":  # click:SELECTOR: a real click on the first match (a JS widget's own button)
        page.locator(rest).first.click()
    elif verb == "keys":  # keys:SELECTOR=text: click into the first match, then type the text with real key presses
        sel, _, text = rest.partition("=")
        el = page.locator(sel).first
        el.click()
        page.keyboard.type(text, delay=40)
    elif verb == "press":  # press:Key: one real key press to whatever has the keyboard (Home, Enter, x)
        page.keyboard.press(rest)
    elif verb == "tap":
        title, _, nth = rest.partition("@")
        by_title = page.locator("[data-kind=button]:visible").filter(has_text=exact(title))  # (a shown one first: a ribbon's other tabs are hidden, D-7601)
        if not by_title.count():
            by_title = page.locator("[data-kind=button]").filter(has_text=exact(title))
        if not by_title.count():  # (no button with that title: the one tagged so, as GTK's step and an agent name it)
            by_title = page.locator(f"[data-kind=button][data-tag={title!r}]")
        if not by_title.count():  # (an Image(on_tap) tagged so: a tappable picture, goal 71)
            by_title = page.locator(f"img.tappable[data-tag={title!r}]")
        target = by_title.nth(int(nth or 0))
        if target.is_visible():
            target.click()
        else:  # (a hidden view's button, a ribbon's other tab: its click as GTK's tap: emits it, D-7601; a person picks the tab first)
            target.dispatch_event("click")
    elif verb in ("type", "submit", "enter"):
        hint, _, text = rest.partition("=")
        field = page.locator(f"input[data-kind=field][placeholder={hint!r}]").first
        if verb in ("type", "enter"):
            field.fill(text)
        if verb in ("submit", "enter"):
            field.press("Enter")  # for "enter": straight after typing, no wait
    elif verb == "link":  # link:Text: the link of that text in a Paragraph, clicked
        page.locator("a[data-kind=run]").filter(has_text=exact(rest)).first.click()
    elif verb == "tick":  # tick:TAG: the tick box tagged TAG (a table's row has no label to find it by)
        page.locator(f"[data-tag={rest!r}] input").first.click()
    elif verb == "dragto":  # dragto:SRC=DST: the view tagged SRC dragged with the mouse onto the view tagged DST (the browser's drag and drop)
        src, _, dst = rest.partition("=")
        page.locator(f"[data-tag={src!r}]").first.drag_to(page.locator(f"[data-tag={dst!r}]").first)
    elif verb == "toggle":
        page.locator("[data-kind=toggle]").filter(has=page.locator("span", has_text=exact(rest))).first.locator("input").click()
    elif verb == "select":
        k, _, option = rest.partition("=")
        page.locator("select[data-kind=dropdown]").nth(int(k)).select_option(label=option)
    elif verb in ("segment", "tab", "radio"):
        k, _, option = rest.partition("=")
        kind = {"segment": "segmented", "tab": "tabs", "radio": "radio"}[verb]
        group = page.locator(f"[data-kind={kind}]").nth(int(k))
        group.locator("label").filter(has=page.locator("span", has_text=exact(option))).first.click()
    elif verb == "textarea":
        k, _, text = rest.partition("=")
        page.locator("textarea[data-kind=textarea]").nth(int(k)).fill(text.replace("\\n", "\n"))
    elif verb == "menu":  # menu:File>Save: open the bar's File menu and choose Save; menu:>Item: the open context menu's item
        title, _, item = rest.partition(">")
        if title:
            page.locator(f".menubar > .menu[data-title={title!r}] > .menu-title").first.click()
            page.wait_for_timeout(50)
            scope = page.locator(f".menubar > .menu[data-title={title!r}]")
        else:
            scope = page.locator(".menu.context")
        scope.locator(f"[data-kind=item][data-title={item!r}]").first.dispatch_event("click")  # (a submenu's item is shown on hover)
    elif verb == "toast":  # toast:Undo: the toast's action button
        page.locator("[data-kind=toast] button[data-action]").filter(has_text=exact(rest)).first.click()
    elif verb == "dismiss":  # dismiss: Escape on what floats (a popover, a context menu, else the dialog)
        page.keyboard.press("Escape")
    elif verb == "shortcut":  # shortcut:Ctrl+Shift+S: a real key press anywhere in the window
        *mods, key = rest.split("+")
        page.keyboard.press("+".join([{"Ctrl": "Control"}.get(m, m) for m in mods] + [key.lower() if len(key) == 1 else key]))
    elif verb == "rightclick":  # rightclick:K=fx,fy: a right click at (x, y) thousandths of canvas K
        k, _, arg = rest.partition("=")
        box = canvas_at(page, k).bounding_box()
        fx, fy = (int(v) / 1000 for v in arg.split(","))
        page.mouse.click(box["x"] + fx * box["width"], box["y"] + fy * box["height"], button="right")
    elif verb == "alert":
        if rest == "Escape":
            page.keyboard.press("Escape")  # the dialog's own cancel
        else:
            page.locator("dialog[data-kind=alert] button").filter(has_text=exact(rest)).first.click()
    elif verb == "back":
        page.locator("[data-kind=navback]").first.click()
    elif verb == "date":
        k, _, value = rest.partition("=")
        page.locator("input[data-kind=date]").nth(int(k)).fill(value)
    elif verb == "scroll":
        k, _, row = rest.partition("=")
        page.locator("[data-kind=list]").nth(int(k)).evaluate(
            "(e, row) => { e.scrollTop = row * Number(e.dataset.rowHeight); e.dispatchEvent(new Event('scroll')); }",
            int(row))
    elif verb == "row":
        k, _, row = rest.partition("=")
        page.locator("[data-kind=list]").nth(int(k)).locator(f'[data-row="{int(row)}"]').click()
    elif verb == "pick":  # pick:Title=/path: choose that file in the FilePicker (a real file input; it uploads)
        title, _, path = rest.partition("=")
        page.locator(f"input.picker-input[data-title={title!r}]").first.set_input_files(path)
    elif verb == "save":  # save:Title=/path: tap the FileSaver; the browser's download is saved at that path
        title, _, path = rest.partition("=")
        with page.expect_download(timeout=10000) as dl:
            page.locator("[data-kind=button]").filter(has_text=exact(title)).first.click()
        dl.value.save_as(path)
    elif verb == "dropfile":  # dropfile:Tag=/path[,/path…]: those files dropped together from outside on the DropTarget tagged Tag (one drop event carrying Files)
        tag, _, paths = rest.partition("=")
        import base64
        files = [[Path(p).name, base64.b64encode(Path(p).read_bytes()).decode()] for p in paths.split(",")]
        page.evaluate("""([tag, files]) => { const t = document.querySelector(`[data-tag="${tag}"]`); const dt = new DataTransfer();
          for (const [name, data] of files) dt.items.add(new File([Uint8Array.from(atob(data), c => c.charCodeAt(0))], name, { type: 'text/plain' }));
          t.dispatchEvent(new DragEvent('drop', { dataTransfer: dt, bubbles: true, cancelable: true })); }""", [tag, files])
        page.wait_for_timeout(500 + 250 * len(files))
    elif verb == "key":  # key:K=shift+ctrl+Name: a real key press, to whatever has the keyboard (a tapped canvas, an open editor)
        _, _, name = rest.partition("=")
        *mods, key = name.split("+")
        page.keyboard.press("+".join([m.capitalize() if m != "ctrl" else "Control" for m in mods] + [key]))
    elif verb == "typekeys":  # typekeys:K=text: real key presses at a fast typist's pace (30 ms apart, no waiting
        _, _, text = rest.partition("=")  # for the editor the first one opens: the keys after it mustn't be lost)
        for part in re.split("(⎋)", text):  # (⏎ Enter, ⎋ Escape: both at the same pace, nothing waits)
            if part == "⎋":
                page.keyboard.press("Escape")
                page.wait_for_timeout(30)
            elif part:
                page.keyboard.type(part.replace("⏎", "\n"), delay=30)
    elif verb in ("drag", "dragat", "doubletap", "zoom", "frames", "tapat", "shifttapat", "holdat", "pressat", "liftat"):  # canvas steps: real mouse input on the canvas
        k, _, arg = rest.partition("=")
        canvas = canvas_at(page, k)
        box = canvas.bounding_box()
        cx, cy = round(box["x"] + box["width"] / 2), round(box["y"] + box["height"] / 2)
        if verb == "doubletap":  # a double click at (x, y) thousandths of the canvas
            fx, fy = (int(v) / 1000 for v in arg.split(","))
            page.mouse.dblclick(box["x"] + fx * box["width"], box["y"] + fy * box["height"])
        elif verb in ("holdat", "pressat", "liftat"):  # as GTK's (goal 84): holdat:K=fx,fy,ms a press held ms, then lifted
            # without moving (the page's pointerup: TAP); pressat:K=fx,fy a press left down (other steps run meanwhile);
            # liftat:K=fx,fy its lift
            parts = [int(v) for v in arg.split(",")]
            x, y = box["x"] + parts[0] / 1000 * box["width"], box["y"] + parts[1] / 1000 * box["height"]
            if verb != "liftat":
                page.mouse.move(x, y)
                page.mouse.down()
            if verb == "holdat":
                page.wait_for_timeout(parts[2] if len(parts) > 2 else 500)
            if verb != "pressat":
                page.mouse.up()
        elif verb == "tapat" or verb == "shifttapat":  # a click at (x, y) thousandths of the canvas (shifttapat: with Shift held)
            fx, fy = (int(v) / 1000 for v in arg.split(","))
            if verb == "shifttapat":
                page.keyboard.down("Shift")
            page.mouse.click(box["x"] + fx * box["width"], box["y"] + fy * box["height"])
            if verb == "shifttapat":
                page.keyboard.up("Shift")
        elif verb == "dragat":  # start at (fx, fy) thousandths of the canvas, move (dx, dy) points
            fx, fy, dx, dy = (int(v) for v in arg.split(","))
            sx, sy = box["x"] + fx / 1000 * box["width"], box["y"] + fy / 1000 * box["height"]
            page.mouse.move(sx, sy)
            page.mouse.down()
            page.mouse.move(sx + dx / 2, sy + dy / 2)
            page.mouse.move(sx + dx, sy + dy)
            page.mouse.up()
        elif verb == "drag":
            dx, dy = (int(v) for v in arg.split(","))
            page.mouse.move(cx, cy)
            page.mouse.down()
            page.mouse.move(cx + dx / 2, cy + dy / 2)
            page.mouse.move(cx + dx, cy + dy)
            page.mouse.up()
        elif verb == "zoom":
            import math
            page.mouse.move(cx, cy)
            page.mouse.wheel(0, -400 * math.log2(float(arg)))  # 4 notches of 100 = 2×
        else:
            n = int(arg)
            # Steady state: skip 10 warm-up frames (the first pull waits for the Play event's round trip).
            start = canvas.evaluate("e => e.mojoui.count") + 10
            canvas.evaluate("(e, want) => new Promise(ok => { const t = setInterval(() => { if (e.mojoui.count >= want) { clearInterval(t); ok(); } }, 20); })",
                            start + n + 1)
            ms = canvas.evaluate("(e, a) => e.mojoui.times[a[1]] - e.mojoui.times[a[0]]", [start, start + n])
            return f"FRAMES: {n} in {ms:.1f} ms = {n / (ms / 1000):.1f} fps, draws {n}"
    elif verb in ("move", "resize"):  # a board object dragged by its header (or its corner) with the mouse
        tag, _, arg = rest.partition("=")
        dx, dy = (int(v) for v in arg.split(","))
        obj = page.locator(f"[data-kind=object][data-tag={tag!r}]").first
        obj.scroll_into_view_if_needed()  # (as a person would: the corner may sit below the fold)
        box = obj.bounding_box()
        sx = box["x"] + (box["width"] - 8 if verb == "resize" else 20)
        sy = box["y"] + (box["height"] - 8 if verb == "resize" else 16)
        page.mouse.move(sx, sy)
        page.mouse.down()
        page.mouse.move(sx + dx / 2, sy + dy / 2)
        page.mouse.move(sx + dx, sy + dy)
        page.mouse.up()
    elif verb == "style":  # style:selector=property: the first match's computed value (STYLE: selector property value)
        sel, prop = rest.rsplit("=", 1)  # (a selector may hold "=": [data-tag=inspector] hr)
        value = page.evaluate("([s, p]) => { const e = document.querySelector(s); return e ? getComputedStyle(e).getPropertyValue(p) : 'none'; }", [sel, prop])
        return f"STYLE: {sel} {prop} {value}"
    elif verb == "js":  # js:expression: its value, as JSON (JS: value): a probe for what the other steps can't ask
        return "JS: " + json.dumps(page.evaluate("(src) => { return eval(src); }", rest))
    elif verb == "attr":  # attr:selector=attribute: the first match's attribute (ATTR: selector attribute value, or none)
        sel, name = rest.rsplit("=", 1)
        value = page.evaluate("([s, a]) => { const e = document.querySelector(s); return e && e.getAttribute(a) !== null ? e.getAttribute(a) : 'none'; }", [sel, name])
        return f"ATTR: {sel} {name} {value[:80]}"
    elif verb == "wait" and rest.isdigit():  # wait:1500: as GTK's wait (= pause), so one step list drives both hosts
        page.wait_for_timeout(int(rest))
    elif verb == "wait":  # until a button with this title appears (e.g. after frames change the screen)
        page.locator("[data-kind=button]").filter(has_text=exact(rest)).first.wait_for(timeout=15000, state="attached")  # (in the page: a ribbon's hidden tab counts, as GTK's waitfor reads the tree, D-7601)
    elif verb == "open" and "." in rest and not page.locator(".menu-title").filter(has_text=exact(rest)).count():
        # open:clip.mp4: a file, as GTK's step opens it: the first file picker on screen whose accept list takes its
        # extension (or any file) gets it; a relative name is looked up in $MOJOUI_DOCUMENTS, then $OMX_DOCUMENTS
        path = Path(rest)
        if not path.is_absolute():
            for d in (os.environ.get("MOJOUI_DOCUMENTS"), os.environ.get("OMX_DOCUMENTS"), str(ROOT)):
                if d and (Path(d) / rest).exists():
                    path = Path(d) / rest
                    break
        ext = path.suffix.lower()
        for el in page.locator("input.picker-input").all():
            accept = [a.strip().lower() for a in (el.get_attribute("accept") or "").split(",") if a.strip()]
            if not accept or ext in accept:
                el.set_input_files(str(path))
                break
        else:
            raise ValueError(f"no file picker takes {rest}")
    elif verb == "pagescroll":  # pagescroll:<points|now>: the first Scroll (a named one first) moved down that far, as GTK's step (goal 92): `SCROLL: at <name> y=<value> max=<most>`
        got = page.evaluate("""(to) => { const all = [...document.querySelectorAll('.scroll')]; const el = all.find(e => e.dataset.keep) || all[0];
            if (!el) return null; const s = el.scrollHeight > el.clientHeight ? el : document.scrollingElement;
            if (to !== 'now') { s.scrollTop = Number(to); s.dispatchEvent(new Event('scroll')); }
            return [el.dataset.keep || '', Math.round(s.scrollTop), Math.max(0, s.scrollHeight - s.clientHeight)]; }""", rest)
        page.wait_for_timeout(200)
        return f"SCROLL: at {got[0]} y={got[1]} max={got[2]}" if got else "SCROLL: none"
    elif verb == "tags":  # tags: (or tags:PREFIX) every tagged view's box, `TAG: <tag> x,y wxh`, as GTK's and UIKit's step (goal 84)
        boxes = page.evaluate("(p) => [...document.querySelectorAll('#mojoui-root [data-tag]')].filter(e => e.dataset.tag.startsWith(p)).map(e => "
                              "{ const b = e.getBoundingClientRect(); return 'TAG: ' + e.dataset.tag + ' ' + Math.round(b.x) + ',' + Math.round(b.y) + ' ' + Math.round(b.width) + 'x' + Math.round(b.height); })", rest)
        return "\n".join(boxes)
    elif verb == "regions":  # regions:/path.json: the page's regions (mojoui/regions.mojo's roles, read from data-tag) in its pixels
        Path(rest).write_text(json.dumps(page.evaluate(REGIONS)) + "\n")
    elif verb == "shot":  # shot:/path.png: a picture now, mid-run (as the GTK step)
        page.screenshot(path=rest, full_page=False)
    elif verb == "pause":  # pause:1000: let animations run that long (as the GTK step does)
        page.wait_for_timeout(int(rest))
    elif verb == "slide":
        k, _, value = rest.partition("=")
        page.locator("input[data-kind=slider]").nth(int(k)).fill(value)
    else:
        raise ValueError(f"unknown step {s}")
    settle(page)


# Every tagged view, and each button in a tagged view, as the Mac's view dump writes it (scripts/parity.py compares them)
RECTS = """() => { const out = []; const r = e => { let b = e.getBoundingClientRect();
    if (getComputedStyle(e).display === 'contents') {  // (its parts join its row: their union is its box, as DUMP's mojouiRect)
      const rs = [...e.children].map(c => c.getBoundingClientRect()).filter(c => c.width || c.height);
      if (rs.length) { const x = Math.min(...rs.map(c => c.left)), y = Math.min(...rs.map(c => c.top));
        b = { x, y, width: Math.max(...rs.map(c => c.right)) - x, height: Math.max(...rs.map(c => c.bottom)) - y }; } }
    return ' @ ' + Math.round(b.x) + ',' + Math.round(b.y) + ' ' + Math.round(b.width) + 'x' + Math.round(b.height); };
  for (const e of document.querySelectorAll('#mojoui-root [data-tag], #mojoui-overlay [data-tag]')) {
    out.push((e.dataset.kind || 'view') + ' #' + e.dataset.tag + r(e));
    for (const b of e.querySelectorAll(':scope [data-kind=button]'))
      if (b.closest('[data-tag]') === e) out.push('  button ' + JSON.stringify((b.textContent || b.title || '').trim()) + r(b)); }
  return out.join(String.fromCharCode(10)); }"""


# The window's regions, by mojoui/regions.mojo's rule (keep the two in step): the shells' role tags (sidebar, toolbar,
# status-bar → status, inspector, mojoui.stage's stage-* regions), a Board's scroller (the sheet) and each Board object with a headline title (card:<title>,
# clipped to its board; left out when scrolled away). Page pixels (the full-page shot's).
REGIONS = """() => { const out = [], roles = { sidebar: 'sidebar', toolbar: 'toolbar', 'status-bar': 'status', inspector: 'inspector',
  'stage-top': 'stage-top', 'stage-left': 'stage-left', 'stage-centre': 'stage-centre', 'stage-right': 'stage-right', 'stage-panel': 'stage-panel', 'stage-bar': 'stage-bar',
  'stage-tv': 'stage-tv', 'stage-tv-card': 'stage-tv-card', 'stage-tv-card-compact': 'stage-tv-card', 'stage-tv-thread': 'stage-tv-thread' };
  const box = e => { const b = e.getBoundingClientRect(); return { x: b.left + scrollX, y: b.top + scrollY, w: b.width, h: b.height }; };
  const push = (name, b) => { if (b.w >= 1 && b.h >= 1) out.push({ name, x: Math.round(b.x), y: Math.round(b.y), w: Math.round(b.w), h: Math.round(b.h) }); };
  for (const e of document.querySelectorAll('#mojoui-root [data-tag]'))
    if (roles[e.dataset.tag] && !e.classList.contains('object')) push(roles[e.dataset.tag], box(e));
  for (const sc of document.querySelectorAll('#mojoui-root .board-scroll')) {
    const c = box(sc); push('sheet', c);
    for (const o of sc.querySelectorAll(':scope > .board > .object')) {
      const t = o.querySelector('.text.headline'); if (!t || !t.textContent.trim()) continue;
      const b = box(o), x0 = Math.max(b.x, c.x), y0 = Math.max(b.y, c.y), x1 = Math.min(b.x + b.w, c.x + c.w), y1 = Math.min(b.y + b.h, c.y + c.h);
      push('card:' + t.textContent.trim(), { x: x0, y: y0, w: x1 - x0, h: y1 - y0 }); } }
  return out; }"""


CSP_PROBE = """window.mojouiCsp = [];
document.addEventListener('securitypolicyviolation', e => window.mojouiCsp.push({ directive: e.violatedDirective, uri: String(e.blockedURI || ''), sample: String(e.sample || '').slice(0, 80) }), true);"""


def web_run(module_dir, steps, shot=None, viewport=(900, 900), tabs=1, rects=None, color_scheme=None, path="", reduced_motion=False, env=None, during=None):
    """Returns (result, output) like a process run: result.returncode is 0 on success.
    tabs > 1: that many pages open against the one server (each runs the steps); the server's own
    log lines (e.g. SHARED: …) come after the page's state. color_scheme: "light" or "dark" (prefers-color-scheme), else Chromium's.
    path: what follows the host's address on the first load (a deep link: "#/models/x/logs"); reduced_motion: the system asks for less motion.
    env: more environment for the server (MOJOUI_AGENT_SOCKET); during(page): called after the steps, with the page open
    (an agent attached to the server acts meanwhile), its returned text joins the output."""
    from playwright.sync_api import sync_playwright

    port = free_port()
    server = subprocess.Popen([sys.executable, str(ROOT / "mojoui/hosts/web.py"), str(module_dir), str(port)],
                              cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=dict(os.environ, **(env or {})))
    # The server's log, read as it's written (a full pipe would stall the server mid-run: a long session's SLOW: lines)
    log_lines = []
    reader = threading.Thread(target=lambda: log_lines.extend(iter(server.stdout.readline, "")), daemon=True)
    reader.start()
    url = f"http://127.0.0.1:{port}/"
    try:
        up = False
        for _ in range(1800):  # apps that load big shared data take a while to start
            try:
                urllib.request.urlopen(url + "static/htmx.min.js", timeout=1)  # cheap: "/" starts an app session
                up = True
                break
            except OSError:
                if server.poll() is not None:
                    reader.join(timeout=5)
                    return SimpleNamespace(returncode=1), "server died:\n" + "".join(log_lines)
                time.sleep(0.1)
        if not up:
            return SimpleNamespace(returncode=1), "server didn't come up in 3 minutes"
        with sync_playwright() as p:
            browser = p.chromium.launch(executable_path=CHROMIUM, headless=True)
            scheme = {"color_scheme": color_scheme} if color_scheme else {}
            if reduced_motion:
                scheme["reduced_motion"] = "reduce"
            geo = os.environ.get("DRIVE_GEO", "")  # (goal 89: "lat,lon[,acc]": the browser's navigator.geolocation answers it, permission granted)
            if geo:
                g = [float(v) for v in geo.split(",")]
                scheme["geolocation"] = {"latitude": g[0], "longitude": g[1], "accuracy": g[2] if len(g) > 2 else 10}
                scheme["permissions"] = ["geolocation"]
            page = browser.new_page(viewport={"width": viewport[0], "height": viewport[1]}, **scheme)
            others = [browser.new_page(viewport={"width": viewport[0], "height": viewport[1]}, **scheme) for _ in range(tabs - 1)]
            for other in others:
                other.goto(url)
                settle(other)
            errors = []
            page.on("pageerror", lambda e: errors.append(str(e)))
            # Every run reads the page's Content-Security-Policy violations and console errors (goal 34 M2)
            console_errors = []
            page.on("console", lambda m: console_errors.append(m.text[:300]) if m.type == "error" else None)
            page.add_init_script(CSP_PROBE)
            if os.environ.get("DRIVE_DEBUG"):  # every event the page posts, and the server's log, on stderr
                page.on("request", lambda r: print("REQ", r.method, r.url.split("/", 3)[-1], (r.post_data or "")[:160], file=sys.stderr) if "/e/" in r.url else None)
                page.on("console", lambda m: print("CONSOLE", m.text[:200], file=sys.stderr))
            page.goto(url + path)
            settle(page)
            extra = ""
            for s in [s for s in steps.split(";") if s]:
                line = step(page, s)
                settle(page)  # (a menu item's click posts and rebuilds the page: the next step must not land mid-rebuild)
                if line:
                    extra += line + "\n"
            if during:
                extra += during(page) or ""
                settle(page)
            out = "NATIVE: Chromium " + browser.version + "\n" + f"HOST PID: {server.pid}\n" + extra + page.evaluate(DUMP) + "\n"
            if rects:
                Path(rects).write_text(page.evaluate(RECTS) + "\n")
            if shot:
                page.screenshot(path=shot, full_page=True)
                out += f"SHOT: {shot}\n"
            seen = page.evaluate("() => window.mojouiCsp || []")
            out += f"CSP: {len(seen)} violations" + "".join(f" | {v['directive']} {v['uri']} {v['sample']}" for v in seen) + "\n"
            if console_errors:
                out += "CONSOLE ERRORS: " + " | ".join(console_errors) + "\n"
            if errors:
                out += "PAGE ERRORS: " + "; ".join(errors) + "\n"
            browser.close()
        server.terminate()
        reader.join(timeout=10)
        out += "".join(l for l in log_lines if HOST_LINE.match(l))
        return SimpleNamespace(returncode=1 if errors else 0), out
    finally:
        server.terminate()
        server.wait(timeout=10)


if __name__ == "__main__":
    shot = sys.argv[3] if len(sys.argv) > 3 else None
    import os
    size = tuple(int(v) for v in os.environ.get("VIEWPORT", "900x900").split("x"))
    r, out = web_run(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else "", shot=shot, viewport=size)
    print(out, end="")
    sys.exit(r.returncode)

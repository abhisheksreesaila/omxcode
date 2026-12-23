"""Writes docs/gallery/index.html: the apps built with omxcode, on editorial paper (docs/paper.css).

  pixi run python scripts/gallery_page.py           # write it
  pixi run python scripts/gallery_page.py --check   # exit 1 when the page isn't what this script writes

Edit the lists below, never the page. A download is listed only after it has been run (Linux: unpacked and started with no
Mojo or pixi, scripts/bare_run.py; Mac: on GitHub's Mac runners, scripts/mac-ci). No web builds here (owner, 2026-11-05).
"""
import html
import sys
from pathlib import Path

PAGE = Path(__file__).resolve().parent.parent / "docs" / "gallery" / "index.html"
SRC = "https://github.com/abhisheksreesaila/omxcode/tree/main/examples/"
REL = "https://github.com/abhisheksreesaila/omxcode/releases/download/"
e = html.escape


def linux(app, text="Linux app"):
    return (text, f"{REL}gallery-apps/{app}-linux-x86_64.tar.gz")


def mac(app, text="Mac app"):
    return (text, f"{REL}gallery-apps/{app}-mac-arm64.zip")


# The three that have their own page: id, its question, what it is, its links, a note, and its screens (button, file, title, line)
BIG = [
    dict(id="omxplorer", question="Which robot runs should I <em>watch first?</em>",
         text="omxplorer puts a table of robot runs, their videos and their sensor readings in one window, on one clock.",
         links=[("See omxplorer", "https://omxlabs.tech/omxplorer/"),
                ("Download for Linux", REL + "linux-app/omxplorer-linux-x86_64.tar.gz"),
                ("Download for Mac", REL + "mac-app/omxplorer-mac-gpu.zip"), ("Source", SRC + "omxplorer")],
         note="Linux needs GTK 4. The Mac version needs Apple Silicon and macOS 26.",
         steps=[("Moment", "img/robots-drop.jpg", "The instant it let go", "One run’s video beside its gripper and joint readings."),
                ("Runs", "img/robots-fleet.jpg", "Every run is a row", "63,344 robot runs in one table."),
                ("Chart", "img/robots-by-lab.jpg", "A chart written as a sentence", "Average success by lab."),
                ("Suspects", "img/robots-ask.jpg", "A shorter list to watch", "2,997 failures where the gripper closed, let go and closed again.")]),
    dict(id="omxconsole", question="Which AI models can I run <em>on my computer?</em>",
         text="omxconsole finds a model that fits your graphics card, runs it, and gives your other apps an address to call.",
         links=[("See omxconsole", "../omxconsole.html"), linux("omxconsole", "Download for Linux"), mac("omxconsole", "Download for Mac"), ("Source", SRC + "console")],
         note="You install MAX, Modular’s engine for running models, yourself. No model has been run on a Mac yet.",
         steps=[("Find", "img/omxconsole-find.png", "See what fits first", "Each result shows how much graphics memory the model needs."),
                ("Run", "img/omxconsole-ready.png", "Copy the address", "The model has answered a first question, so it’s ready."),
                ("Keep", "img/omxconsole-models.png", "Everything in one list", "The models on your computer."),
                ("Keys", "img/omxconsole-keys.png", "One key for each app", "Cancel one without touching the others.")]),
    dict(id="omxome", question="What should a shared screen <em>remember about you?</em>",
         text="omxome is a home assistant prototype that lives on our kitchen counter. Ask it something, and keep the answer on the screen if you want it there tomorrow.",
         links=[("See omxome", "../omxome.html"), ("Source", SRC + "omx")],
         note="There’s no download. You build it yourself, on Linux with NVIDIA cards.",
         steps=[("Day", "../img/omx/stage-day.jpg", "The day at a glance", "What you pinned on the left, what matters now in the middle."),
                ("Map", "../img/omx/clip-map.jpg", "Ask, and it shows you", "A map that moves to each stop."),
                ("Live", "../img/omx/clip-live.jpg", "Things that change", "A game’s score, a flight, the pasta timer."),
                ("Explain", "../img/omx/clip-cards.jpg", "A drawing made for the question", "How a heat pump works.")]),
]

# Smaller apps with a picture: id, name, line, picture, what the picture shows, links
APPS = [
    ("globe", "Globe", "A 3D Earth with 5.5 million aircraft reports. One short function works out the colour of every pixel, on the graphics card.",
     "img/globe-linux.jpg", "The Earth at night with aircraft reports drawn over it", [linux("globe"), mac("globe"), ("Source", SRC + "globe")]),
    ("data-lens", "Data Lens", "Twenty million points you can pan and zoom. Maps and photo apps can be built the same way.",
     "img/lens-linux.jpg", "Twenty million points drawn as a cloud", [linux("lens"), mac("lens"), ("Source", SRC + "lens")]),
    ("agent-uis", "Agent screens", "Ask an agent for a map or a dashboard, and it answers with real buttons and charts instead of text.",
     "img/agents-dashboard.png", "A sales dashboard made by an agent", [("How it works", "../agents.html"), ("Source", SRC + "agentchat")]),
    ("analytics", "Analytics", "A sales dashboard over 20 million rows. Click one bar and the other charts follow.",
     "img/analytics-crossfilter.png", "Linked sales charts, filtered by one bar", [("Source", SRC + "analytics")]),
    ("workbook", "Workbook", "A spreadsheet with 20 million rows, a pivot table and linked charts.",
     "img/workbook-filtered.png", "A sheet, a pivot table and charts filtered together", [("Source", SRC + "workbook")]),
    ("js-widgets", "JavaScript widgets", "A code editor and charts from npm, inside a native app. On Linux it needs WebKitGTK 6.0.",
     "img/widgets-gtk-light.png", "A JavaScript code editor and chart inside a native window", [linux("widgets"), mac("widgets"), ("Source", SRC + "widgets")]),
]

# The rest: name, line, links
MORE = [
    ("Sketch", "Drawing with a pressure-sensitive pen.", [linux("sketch"), mac("sketch"), ("Source", SRC + "sketch")]),
    ("Jot", "Notes in a local database, searched as you type.", [linux("jot"), mac("jot"), ("Source", SRC + "jot")]),
    ("Keeper", "Watches a folder and keeps it searchable, even with its window closed.", [linux("keeper"), ("Source", SRC + "keeper")]),
    ("To-do", "One small app, drawn with each system’s own buttons and lists.", [linux("todo"), ("Source", SRC + "todo")]),
    ("SaaS blocks", "Google sign-in, a database for each customer, and Stripe payments.", [linux("saas"), ("Source", SRC + "saas")]),
    ("Dictate", "Talk, and the words appear. The speech model runs on your own graphics card.", [("Source", SRC + "dictate")]),
]


def links(items):
    return '<div class="get">' + "".join(f'<a href="{e(u)}">{e(t)}</a>' for t, u in items) + "</div>"


def big(a, i):
    btn = "".join(f'<button aria-pressed="{str(k == 0).lower()}" data-src="{f}" data-alt="{e(a["id"])}: {e(t)}" data-title="{e(t)}" data-text="{e(s)}">{e(b)}</button>'
                  for k, (b, f, t, s) in enumerate(a["steps"]))
    _, f, t, s = a["steps"][0]
    return f'''<section{' class="tint"' if i % 2 == 0 else ""} id="{a["id"]}"><div class="wrap essay"><div><p class="label">{a["id"]}</p><h2>{a["question"]}</h2>
<div class="prose" style="margin-top:24px"><p>{a["text"]}</p>
<p class="note">{a["note"]}</p></div>{links(a["links"])}</div>
<figure class="tour" data-steps><div class="seg" role="group" aria-label="Screens of {a["id"]}">{btn}</div>
<div class="screen fixed" style="margin-top:14px"><img src="{f}" width="1440" height="900" loading="lazy" alt="{e(a["id"])}: {e(t)}"></div>
<div class="read" aria-live="polite"><b>{e(t)}</b><span>{e(s)}</span></div></figure></div></section>
'''


def app(a):
    aid, name, line, img, alt, ls = a
    return f'<article id="{aid}"><img src="{img}" loading="lazy" alt="{e(alt)}"><h3>{e(name)}</h3><p>{e(line)}</p>{links(ls)}</article>\n'


def page():
    more = "".join(f"<li><h3>{e(n)}</h3><p>{e(t)}</p>{links(ls)}</li>\n" for n, t, ls in MORE)
    return f'''<!doctype html>
<!-- written by scripts/gallery_page.py; edit it there -->
<html lang="en">
<head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>omxcode · What can you build with it?</title>
<meta name="description" content="Apps built with omxcode: a robotics workbench, a runner for AI models, a home assistant and twelve smaller ones, with their source and downloads.">
<meta property="og:title" content="What can you build with omxcode?">
<meta property="og:url" content="https://omxlabs.tech/omxcode/gallery/"><meta name="author" content="Abhishek Sreesaila"><meta name="theme-color" content="#faf9f4">
<link rel="canonical" href="https://omxlabs.tech/omxcode/gallery/"><link rel="icon" href="../img/logo.svg" type="image/svg+xml">
<link rel="preload" href="../omxqua/fonts/newsreader-variable.woff2" as="font" type="font/woff2" crossorigin>
<link rel="stylesheet" href="../paper.css"><script defer src="../tour.js"></script>
</head>
<body class="px-code">
<a class="skip" href="#main">Skip to content</a>
<header class="wrap mast"><a class="brand" href="../">omxcode</a><nav><a href="#omxplorer">Main apps</a><a href="#smaller">Smaller ones</a><a href="https://omxlabs.tech/">omxlabs</a></nav><a class="solid" href="../start.html">Build one</a></header>
<main id="main">
<div class="wrap" style="padding-block:clamp(48px,6vw,88px)"><p class="label">The gallery</p>
<h1 style="max-width:13em">What can you <em>build with it?</em></h1>
<p class="lede">I test omxcode by building real apps with it. Three of them have grown into projects of their own. The others each try one thing.</p>
<p class="by">All of them designed and built by <a href="https://profile.omxlabs.tech/">Abhishek Sreesaila</a>.</p></div>

{"".join(big(a, i) for i, a in enumerate(BIG))}
<section id="smaller"><div class="wrap"><p class="label">Smaller ones</p><h2 style="margin-top:14px">One idea <em>at a time.</em></h2>
<div class="apps">
{"".join(app(a) for a in APPS)}</div>
<ul class="three more">
{more}</ul>
<p class="note" style="margin-top:44px;max-width:46em">These are early versions. Apple hasn’t notarised the Mac apps, so if macOS refuses to open one, run <code>xattr -dr com.apple.quarantine</code> on it. I test on one Linux machine with an RTX 3090, and on GitHub’s Macs.</p></div></section>
</main>
<footer class="wrap"><div class="row"><a href="https://profile.omxlabs.tech/">Abhishek Sreesaila</a><a href="https://omxlabs.tech/">omxlabs</a><a href="../">omxcode</a><a href="../components.html">Components</a><a href="https://github.com/abhisheksreesaila/omxcode">GitHub</a></div><p>omxcode is open source under the MIT licence. Mojo and MAX are trademarks of Modular Inc. omxlabs is independent and not affiliated with or endorsed by Modular.</p></footer>
</body>
</html>
'''


if __name__ == "__main__":
    if "--check" in sys.argv:
        ok = PAGE.read_text() == page()
        print("docs/gallery/index.html is current" if ok else "stale: run pixi run python scripts/gallery_page.py")
        sys.exit(0 if ok else 1)
    PAGE.write_text(page())
    print("wrote docs/gallery/index.html")

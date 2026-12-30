"""File > Publish to server… on the desktop (mojoui.publish, robotics round 1 S1), end to end: the GTK app and an omxplorer
Server as two programs with a copy of the same data each, a keyring of the test's own, and a browser opening the link.

    pixi run python tests/test_publish.py [--starter DIR] [--shots DIR]    # prints "S1 PUBLISH TESTS PASSED"

--starter: a robot starter folder (scripts/starter.py; read only, copied): the failed-shirt investigation. Needs
build/omxplorer/linux and build/omxplorer/web, gnome-keyring-daemon, secret-tool and dbus-run-session.
"""

import argparse
import json
import os
import re
import secrets
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
APP = Path(os.environ.get("OLD_APP", ROOT / "build/omxplorer/linux/omxplorer"))


def own_keyring():
    """Runs this file again inside a session bus with a home of its own: the person's keyring is never spoken to."""
    td = tempfile.mkdtemp(prefix="omx-publish-", dir=ROOT / "build")
    try:
        env = {k: v for k, v in os.environ.items() if k not in ("DBUS_SESSION_BUS_ADDRESS", "GNOME_KEYRING_CONTROL", "SSH_AUTH_SOCK")}
        for name, sub in (("HOME", "home"), ("XDG_DATA_HOME", "home/data"), ("XDG_CONFIG_HOME", "home/config"),
                          ("XDG_CACHE_HOME", "home/cache"), ("XDG_STATE_HOME", "home/state"), ("XDG_RUNTIME_DIR", "run")):
            (Path(td) / sub).mkdir(parents=True, exist_ok=True)
            env[name] = str(Path(td) / sub)
        os.chmod(Path(td) / "run", 0o700)
        env["PUBLISH_TEST_DIR"] = td
        env.update(GTK_A11Y="none", GTK_USE_PORTAL="0")
        env.setdefault("PLAYWRIGHT_BROWSERS_PATH", str(Path.home() / ".cache/ms-playwright"))
        # (a bus that starts no service by itself: the desktop's portals would mount a folder in here, and only this keyring answers)
        bus = Path(td) / "bus.conf"
        bus.write_text('<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">'
                       f'<busconfig><type>session</type><listen>unix:dir={td}/run</listen><auth>EXTERNAL</auth><policy context="default"><allow send_destination="*" '
                       'eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy></busconfig>')
        return subprocess.call(["dbus-run-session", f"--config-file={bus}", "--", sys.executable, __file__, *sys.argv[1:]], env=env)
    finally:
        for p in Path(td).rglob("*"):  # (the server keeps snapshots read-only)
            if p.is_dir() and not p.is_symlink():
                p.chmod(0o700)
        shutil.rmtree(td)


def start_server(td, data, key):
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    log = open(td / "server.log", "w")
    p = subprocess.Popen(["bash", str(ROOT / "scripts/omxplorer-server"), "--data", str(data), "--state", str(td / "state"), "--host", "127.0.0.1",
                          "--port", str(port), "--cpu"], stdout=log, stderr=subprocess.STDOUT, start_new_session=True, env=dict(
                              os.environ, OMX_ACCESS_KEY=key, OMX_CONFIG=str(td / "server-config"), MOJOUI_PYTHON=sys.executable))
    base = f"http://127.0.0.1:{port}"
    for _ in range(300):
        try:
            urllib.request.urlopen(base + "/health", timeout=2).read()
            return p, base
        except OSError:
            assert p.poll() is None, (td / "server.log").read_text()[-2000:]
            time.sleep(0.2)
    raise AssertionError("the server didn't start")


def shares(base, key):
    with urllib.request.urlopen(urllib.request.Request(base + "/api/shares", headers={"Authorization": "Bearer " + key}), timeout=10) as r:
        return json.load(r)["shares"]


def desktop(td, name, data, steps, shots, server="", then=None):
    env = dict(os.environ, OMX_DATA_DIR=str(data), OMX_STARTER=str(data), OMX_DOCUMENTS=str(td / "documents"), OMX_CONFIG=str(td / "config"),
               OMX_PUBLISH_SERVER=server, MOJOUI_TEST=";".join([*steps, "pause:2000"]), MOJOUI_SHOT=str(td / "last.png"), MOJOUI_AGENT_SOCKET=str(td / "agent.sock"), CUDA_VISIBLE_DEVICES="")
    p = subprocess.Popen([str(APP)], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    ends = threading.Timer(60, p.kill)
    ends.start()
    last = "WAITED: " + [x for x in steps if x.startswith("waitfor:")][-1][8:].rsplit("=", 1)[0]
    out = ""
    for x in p.stdout:
        out += x
        if x.startswith(last):  # (the display itself: a dialog is a window of its own here, not in the app's picture)
            time.sleep(0.8)
            subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-f", "x11grab", "-draw_mouse", "0", "-video_size", "1440x900", "-i", os.environ["DISPLAY"],
                            "-frames:v", "1", str(shots / f"{name}.png")], check=True)
            if then:
                then()
    ends.cancel()
    code = p.wait()
    (td / f"{name}.log").write_text(out)
    assert code == 0 and "TEST: no " not in out, f"{name}: exit {code}\n" + "\n".join(
        x for x in out.splitlines() if "TEST" in x or "WAITED" in x or "rror" in x)[-2500:]
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--starter", default=str(ROOT / "build/starter/robot-lean"))
    ap.add_argument("--shots", default=str(ROOT / "build/s1/shots"))
    args = ap.parse_args()
    td, shots = Path(os.environ["PUBLISH_TEST_DIR"]), Path(args.shots)
    shots.mkdir(parents=True, exist_ok=True)
    subprocess.run(["gnome-keyring-daemon", "--unlock", "--components=secrets", "--daemonize"], input=b"test", check=True, stdout=subprocess.DEVNULL)
    import headless
    headless.ensure()
    shutil.copytree(args.starter, td / "desk")
    shutil.copytree(args.starter, td / "team")
    os.chmod(td / "team/clips", 0o755)
    clip = "clips/F00118.mp4"
    (td / "team" / clip).rename(td / "held.mp4")  # (the team's copy lacks the failed run's video, at first)
    key = "team-" + secrets.token_urlsafe(24)
    server, base = start_server(td, td / "team", key)
    try:
        story = ["waitfor:Explore on my own=30000", "tap:Explore on my own", "waitfor:sensor_log=10000", "pause:500"]
        ask = ["menu:File>Publish to server…", "waitfor:Check=5000"]
        # 0. an agent attached to the app: no tool for the dialog or what opens it, its link refuses both by number, shows it
        # nothing typed there, and lets it change nothing (the investigation about to be published) until the person is done
        desktop(td, "agent-before", td / "desk", [*story, "pause:3000"], shots, base, lambda: agent_kept_out(td / "agent.sock", False))
        desktop(td, "agent", td / "desk", story + ask + ["type:publish-key=typed-by-a-person", "waitfor:Check=5000", "pause:3000"], shots, base, lambda: agent_kept_out(td / "agent.sock", True))
        assert shares(base, key) == [] and "/api/publish" not in (td / "server.log").read_text()
        print("agent: ok | no tool, refused by number, sees nothing typed, changes nothing meanwhile")
        # 1. nothing typed right: said in words, no Publish offered; then the right key: what the server has and hasn't
        out = desktop(td, "missing", td / "desk", story + ask + [
            "type:publish-server=" + base + "/", "tap:Check", "waitfor:Type the team key for " + base + "=8000",
            "type:publish-key=not-the-key", "tap:Check", "waitfor:The server didn't take that key=8000",
            "type:publish-key=" + key, "tap:Check", f"waitfor:Missing: {clip}=15000", "waitfor:Publish anyway=1000"], shots)
        print("missing: ok |", *re.findall(r"WAITED: (Missing.*)", out))
        assert shares(base, key) == [], "nothing is published before Publish"
        assert key not in out.replace("publish-key=" + key, ""), "the key is in the app's output"
        # 2. the clip put in the team's folder; the key comes from the keyring; published; the link copied
        (td / "held.mp4").rename(td / "team" / clip)
        out = desktop(td, "published", td / "desk", story + ask + [
            "tap:Check", "waitfor:Publish=15000", "tap:Publish", "waitfor:Copy link=20000"], shots, base, lambda: link_kept(td / "agent.sock"))
        link = re.search(re.escape(base) + r"/s/[\w-]+", out)
        assert link, "no link on the screen:\n" + out[-2500:]
        assert key not in out, "the key is in the app's output"
        assert len(shares(base, key)) == 1, shares(base, key)
        for p in [*(td / "documents").rglob("*"), *(td / "config").rglob("*"), *(td / "home").rglob("*"), td / "server.log"]:
            assert not p.is_file() or key.encode() not in p.read_bytes(), f"the key is in {p}"
        print("published: ok | the key came from the keyring and is in no file")
        look(link.group(0), shots)
    finally:
        os.killpg(server.pid, signal.SIGTERM)
        server.wait(15)
    print("S1 PUBLISH TESTS PASSED")


def link_kept(path):
    """The share's link is on the clipboard and in the person's dialog, and in neither for an agent."""
    sys.path.insert(0, str(ROOT / "mojoui/hosts"))
    import agent
    view = agent.Link(path).call({"op": "view"})
    clips = [n for n in view["nodes"] if n["kind"] == 33]  # (CLIPBOARD)
    assert clips and clips[0]["value"] > 0, "nothing was put on the clipboard"
    assert "/s/" not in json.dumps(view), "the share's link is in the agent's view"


def agent_kept_out(path, dialog):
    sys.path.insert(0, str(ROOT / "mojoui/hosts"))
    import agent
    host = agent.Host(attach=path)
    view = host.link.call({"op": "view"})
    raw = json.dumps(view)
    assert "typed-by-a-person" not in raw, "the typed team key is in the agent's view"
    assert not re.search(r"publish-(key|server|check)|Team key", raw), "what is in the person's dialog is in the agent's view"
    nodes = view["nodes"]
    private = [i for i, n in enumerate(nodes) if n["name"] == ("person-only-publish-dialog" if dialog else "person-only-publish")]
    assert private, [n["name"] for n in nodes if n["name"]]
    for i in private:  # (all under it too: the numbers stay)
        private.extend(nodes[i]["children"])
    save = next(i for i, n in enumerate(nodes) if n["kind"] == agent.ITEM and n["text"].startswith("Save"))
    if dialog:
        assert host.actions == [] and "only the person at the screen" in host.call("screen", {}), [a.name for a in host.actions]
        assert len(private) > 8
    else:
        assert host.actions and not [a.name for a in host.actions if "publish" in a.name], [a.name for a in host.actions]
    why = {"ok": False, "error": "a dialog only a person can answer is open" if dialog else "only a person can do that"}
    for node in [*private, *([save] if dialog else [])]:
        for op in ({"op": "event"}, {"op": "event", "second": 1}, {"op": "gesture", "kind": 3}, {"op": "key", "name": "Enter"}):
            got = host.link.call({**op, "node": node, "text": "http://127.0.0.1:1"})
            assert got == why, (nodes[node]["name"], op, got)
    if dialog:
        assert host.link.call({"op": "set", "tag": "x", "id": 0, "field": "value", "value": "1"}) == why
        got = host.link.call({"op": "describe", "node": private[-1]})
        assert got == {"ok": False, "error": "only a person can do that"}, got


def look(link, shots):
    """The link in a browser with no sign-in: the investigation is there, its video plays from the team's folder."""
    from playwright.sync_api import sync_playwright
    with sync_playwright() as p:
        b = p.chromium.launch()
        page = b.new_page(viewport={"width": 1440, "height": 900})
        got = []
        page.on("response", lambda r: got.append((r.status, r.headers.get("content-type", ""), r.url)))
        page.goto(link, wait_until="domcontentloaded")
        page.get_by_text("63,344").first.wait_for(timeout=30000)
        page.get_by_role("button", name="sensor_log").first.wait_for(timeout=10000)
        page.get_by_role("button", name="Show Sidecar").click()  # (where the video beside a run lives, here as on the desktop)
        page.get_by_text("/ 0:16").first.wait_for(timeout=15000)  # (the player knows its length once the clip is decoded: drawn on a canvas, no <video>)
        page.wait_for_timeout(500)
        page.screenshot(path=str(shots / "link.png"))
        b.close()
    assert not [g for g in got if g[0] >= 500], [g for g in got if g[0] >= 500]
    print("link: ok | opens without a sign-in; the 63,344 runs, the sensor log and the failed run's video are there")


if __name__ == "__main__":
    sys.exit(main() if "PUBLISH_TEST_DIR" in os.environ else own_keyring())

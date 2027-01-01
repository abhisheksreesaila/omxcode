"""Runs a packaged Linux app once as an Intel processor would (D-12616): qemu imitates one (Skylake: AVX2, no AVX-512, no SSE4A)
and stops at an instruction it doesn't have, as the real one does. On a machine whose own processor is an Intel one the app runs
on that too, without imitation. It says which was done.
  pixi run python scripts/intel_run.py dist/omxplorer-linux-x86_64 [omxplorer]      (the folder; the app's name when it isn't in the folder's)
Headless, its own HOME, no graphics card. omxplorer opens a CSV with a date and a time and makes the table, and
answers questions in accented, Chinese, Arabic and emoji text over another; omxconsole's server
answers /v1/models and /admin/models on a free port, letter for letter as on an AMD processor, and its window talks to that
server, never to one this person runs; any app opens its window and is still there afterwards. Exit 0: it ran; exit 1: it stopped, or it couldn't be run at all (no
qemu-x86_64-static and no Intel processor, or no Xvfb)."""
import json
import os
import resource
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
INTEL, AMD = "Skylake-Client-v3", "EPYC"
HERE = "this processor"  # (no imitation)
CSV = "id,day,at,amount\n1,2026-05-01,2026-05-01 09:05:00,10\n2,2026-05-02,2026-05-02 14:30:15,20\n"
WAIT = 180  # (imitated, on a busy machine: tens of times slower than the real one)


class Ran:
    """A program on an imitated processor, or on HERE; `why()` says how it ended ("" still running)."""

    def __init__(self, cpu, argv, tmp, extra):
        home = tmp / ("home-" + cpu.replace(" ", "-") + "-" + Path(argv[0]).name)
        home.mkdir(exist_ok=True)
        # (no session bus: an app that runs once would find the person's own copy there and open that one's window instead)
        env = {k: v for k, v in os.environ.items() if not k.startswith(("XDG_", "LD_", "CONDA", "PYTHON", "MOJO", "PIXI", "OMX_", "MXC_", "DBUS_"))}
        env |= {"HOME": str(home), "XDG_DATA_HOME": str(home / "d"), "XDG_CONFIG_HOME": str(home / "c"), "XDG_CACHE_HOME": str(home / "k"),
                "PATH": "/usr/bin:/bin", "CUDA_VISIBLE_DEVICES": "", "GSK_RENDERER": "cairo", "GDK_DISABLE": "gl,vulkan"} | extra
        self.log = tmp / (home.name + ".log")
        self.p = subprocess.Popen([*([] if cpu == HERE else ["qemu-x86_64-static", "-cpu", cpu]), *map(str, argv)], cwd="/", env=env, stdout=self.log.open("w"),
                                  stderr=subprocess.STDOUT, start_new_session=True)

    def why(self):
        r = self.p.poll()
        if r is None:
            return ""
        tail = " | ".join(self.log.read_text(errors="replace").strip().splitlines()[-3:])[-300:]
        return ("stopped by " + signal.Signals(-r).name if r < 0 else f"ended with {r}") + ": " + tail

    def until(self, ready, what):
        t0 = time.time()
        while time.time() - t0 < WAIT:
            if self.why():
                raise SystemExit(f"intel: {what}: {self.why()}")
            got = ready()
            if got:
                return got
            time.sleep(0.3)
        raise SystemExit(f"intel: {what}: nothing after {WAIT} s")

    def stop(self):
        for s in (signal.SIGTERM, signal.SIGKILL):
            if self.p.poll() is None:
                os.killpg(self.p.pid, s)
                try:
                    self.p.wait(8)
                except subprocess.TimeoutExpired:
                    pass


def window(folder, cpu, name, tmp):
    """The app's window opens and stays; omxplorer reads the dated CSV and makes its table; omxconsole finds the server beside it."""
    import headless
    from agent_client import Client
    if not headless.ensure():
        raise SystemExit("intel: NOT RUN (no Xvfb in this environment)")
    csv = tmp / "dates.csv"
    csv.write_text(CSV)
    sock = tmp / "app.sock"
    app = folder / (name + ".bin")  # (the program itself, when `name` is a script that starts it: widgets)
    if not app.exists():
        app = folder / name
    server = served(folder, cpu, tmp, "mxc-window") if (folder / "consoled").exists() else None
    r = None
    try:
        r = Ran(cpu, [app] + ([csv] if name == "omxplorer" else []), tmp, {"MOJOUI_AGENT_SOCKET": str(sock), "MOJOUI_WINDOW": "1000x700"} | (server[1] if server else {}))
        r.until(sock.exists, name + "'s window")
        said = "its window opens"
        if server:
            up = f"CONSOLED UP: http://127.0.0.1:{server[2]} (already running)"
            r.until(lambda: up in r.log.read_text(errors="replace"), name + " and the server beside it")
            said += " and talks to that server"
        if name == "omxplorer":
            c = Client(attach=sock)

            def made():
                names = c.names()
                make = [t for t in ("create-table", "import-create") if t in names]
                return bool(make) and (c.call(make[0]) or True)
            r.until(made, "the CSV's Import step")
            r.until(lambda: "2026-05-01 09:05:00" in screen(sock), "the table with its dates")
            said += ", a CSV's dates and times are in its table"
        t0 = time.time()
        r.until(lambda: time.time() - t0 > 5, name)
        return said
    finally:
        for ran in (r, server and server[0]):
            if ran:
                ran.stop()


# A CSV with dates whose name, columns and values are in many alphabets (SQL knows its table as caf), and questions about it
LETTERS = "café 日本 مرحبا 😀.csv"
COLUMNS = ["id", "día", "città é", "城市 😀", "المدينة", "größe"]
PLACES = [("café", "北京", "القاهرة"), ("naïve, \"ß\" İ", "上海 😀", "مرحبا بالعالم"), ("plain", "日本語", "بيروت 🚀"), ("é", "😀🚀", "عمّان"), ("Übung", "東京, 都", "x")]
ROWS = [(i, f"2026-{1 + i % 12:02}-{1 + i % 28:02}", *PLACES[i % 5], i * 37 % 400) for i in range(60)]
LETTER_QUESTIONS = {
    "an accented value": 'SELECT "città é", COUNT(*) AS n FROM caf WHERE "città é" = \'café\' GROUP BY "città é"',
    "Chinese and emoji": 'SELECT "城市 😀" AS "市 é", SUM("größe") AS "合計 🚀" FROM caf WHERE "城市 😀" IN (\'北京\', \'上海 😀\', \'😀🚀\') GROUP BY "城市 😀" ORDER BY 2',
    "Arabic": 'SELECT "المدينة" AS "اسم", MAX(id) AS a FROM caf WHERE "المدينة" LIKE \'%مرحبا%\' OR "المدينة" = \'القاهرة\' GROUP BY "المدينة" ORDER BY a',
    "dates beside them": 'SELECT "città é", MIN("día") AS "primero é", MAX("día") AS last FROM caf WHERE "día" >= \'2026-06-01\' GROUP BY "città é" ORDER BY MIN(id), 1',
    "in comments": '-- 😀 مرحبا 日本 é\nSELECT COUNT(*) AS n, SUM("größe") AS s FROM caf WHERE "größe" > 100 -- né 城市 🚀',
    "a label per row": 'SELECT id, CASE WHEN "città é" = \'é\' THEN \'é 是\' WHEN "المدينة" = \'x\' THEN \'لا 😀\' ELSE \'—\' END AS "是 é" FROM caf WHERE "día" < \'2026-02-20\' ORDER BY id',
}


def letters(folder, cpu, tmp):
    """omxplorer opens that CSV and answers those questions; each exported answer has to be SQLite's."""
    import csv
    import sqlite3
    import headless
    from agent_client import Client
    sys.path.insert(0, str(ROOT / "tests"))
    from test_sql_answers_app import ask_all
    if not headless.ensure():
        raise SystemExit("intel: NOT RUN (no Xvfb in this environment)")
    docs = tmp / "docs"
    docs.mkdir()
    with open(tmp / LETTERS, "w", newline="", encoding="utf-8") as f:
        csv.writer(f, lineterminator="\n").writerows([COLUMNS, *ROWS])
    db = sqlite3.connect(":memory:")
    db.execute("CREATE TABLE caf (" + ", ".join(f'"{c}" {"INTEGER" if c in ("id", "größe") else "TEXT"}' for c in COLUMNS) + ")")
    db.executemany("INSERT INTO caf VALUES (?, ?, ?, ?, ?, ?)", ROWS)
    want = {}
    for name, sql in LETTER_QUESTIONS.items():
        cur = db.execute(sql)
        want[name] = ([c[0] for c in cur.description], [list(r) for r in cur])
        assert want[name][1], f"{name}: a question with no answer shows nothing"
    sock = tmp / "letters.sock"
    r = Ran(cpu, [folder / "omxplorer", tmp / LETTERS], tmp, {"MOJOUI_AGENT_SOCKET": str(sock), "MOJOUI_WINDOW": "1000x700", "OMX_DOCUMENTS": str(docs)})
    try:
        r.until(sock.exists, "omxplorer's window on " + LETTERS)
        c = Client(attach=sock)

        def press(name, **value):
            r.until(lambda: name in c.names(), f"{LETTERS}: {name}")
            c.call(name, **value)
        press("create-table")
        r.until(lambda: "القاهرة" in screen(sock) and "2026-02-02" in screen(sock), "the table of " + LETTERS)
        press("insert-sql-query")

        def ask(sql):
            press("sql", text=sql)
            press("run-query")
            r.until(lambda: "export-query-1" in c.names() or said(), "an answer to " + sql)

        def said():
            link = agent_host().Link(sock)
            try:
                return " ".join(n["text"] for n in link.call({"op": "view"})["nodes"] if n["name"] == "query-said")
            finally:
                link.sock.close()
        bad = ask_all(docs, ask, lambda: press("export-query-1"), said, LETTER_QUESTIONS, want, patience=WAIT)
        if r.why() or bad:
            raise SystemExit("intel: " + (r.why() or "; ".join(bad)))
        return f"{len(want)} questions in accented, Chinese, Arabic and emoji text over dated rows are answered as SQLite does"
    finally:
        r.stop()


def agent_host():
    import importlib.util
    spec = importlib.util.spec_from_file_location("agent_host", ROOT / "mojoui/hosts/agent.py")
    agent = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(agent)
    return agent


def screen(sock):
    """Every text on the app's screen, and what its drawn views say (the grid's cells)."""
    agent = agent_host()
    link = agent.Link(sock)
    try:
        nodes = link.call({"op": "view"})["nodes"]
        out = [n["text"] for n in nodes]
        out += [link.call({"op": "describe", "node": i, "first": 0, "count": 5}).get("text", "") for i, n in enumerate(nodes) if n["kind"] == agent.CANVAS]
        return "\n".join(out)
    finally:
        link.sock.close()


def served(folder, cpu, tmp, home):
    """The console's server on an imitated `cpu`, on a free port with a home of its own: (it, what points a program at it, the port)."""
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    env = {"MXC_HOME": str(tmp / home), "MXC_PORT": str(port), "MXC_ADMIN_KEY": "intel-run", "MXC_MAX": "/nonexistent/max"}
    r = Ran(cpu, [folder / "consoled"], tmp, env)

    def listening():
        with socket.socket() as s:
            return s.connect_ex(("127.0.0.1", port)) == 0
    try:
        r.until(listening, f"consoled on {cpu}")
    except BaseException:
        r.stop()
        raise
    return r, env, port


def answers(folder, cpu, tmp):
    """What the console's server says on an imitated `cpu`: (status, body) of its two lists, and what omxc prints."""
    r, env, port = served(folder, cpu, tmp, "mxc-" + cpu)

    key = ""  # (an app's key, made below: /v1 is for those who have one)

    def ask(path):
        q = urllib.request.Request(f"http://127.0.0.1:{port}{path}", headers={"X-Mst-Admin": "intel-run", "Authorization": f"Bearer {key}"})
        try:
            with urllib.request.urlopen(q, timeout=60) as a:
                return a.status, a.read().decode()
        except urllib.error.HTTPError as e:
            return e.code, e.read().decode()

    def omxc(*words):
        """What the command prints (qemu's own warnings left out)."""
        c = Ran(cpu, [folder / "omxc", *words], tmp, env)
        try:
            c.p.wait(WAIT)
        except subprocess.TimeoutExpired:
            c.stop()
        if c.p.returncode != 0:
            raise SystemExit(f"intel: omxc {words[0]} on {cpu}: {c.why()}")
        return "\n".join(l for l in c.log.read_text().splitlines() if not l.startswith("qemu-"))
    try:
        made = omxc("keys", "create", "intel-run")
        key = json.loads(made[made.index("{"):])["key"]
        out = []
        for path in ("/v1/models", "/admin/models"):
            try:
                out.append((path, *ask(path)))
            except (OSError, urllib.error.URLError) as e:
                time.sleep(1)
                raise SystemExit(f"intel: consoled at {path} on {cpu}: {r.why() or e}")
        return out + [("omxc models", 0, omxc("models"))]
    finally:
        r.stop()


def real_intel():
    """This machine's processor, when it's an Intel one ("" otherwise)."""
    said = dict(l.split(":", 1) for l in Path("/proc/cpuinfo").read_text().split("\n\n")[0].splitlines() if ":" in l)
    said = {k.strip(): v.strip() for k, v in said.items()}
    return said.get("model name", "an Intel processor") if said.get("vendor_id") == "GenuineIntel" else ""


def main():
    folder = Path(sys.argv[1]).resolve()
    name = sys.argv[2] if len(sys.argv) > 2 else folder.name.removesuffix("-linux-x86_64")
    here, qemu = real_intel(), bool(shutil.which("qemu-x86_64-static"))
    if not here and not qemu:
        raise SystemExit("intel: NOT RUN: no qemu-x86_64-static here (install qemu-user-static) and this isn't an Intel processor")
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    said = {}  # what the console's server answered, by processor: the same on each
    for cpu, name_of_it in [(HERE, here)] * bool(here) + [(INTEL, INTEL + ", imitated")] * qemu:
        with tempfile.TemporaryDirectory(prefix="intel-", dir=os.environ.get("XDG_RUNTIME_DIR")) as tmp:
            tmp = Path(tmp)
            did = []
            if (folder / "consoled").exists():
                for one in (cpu, AMD) if qemu and not said else (cpu,):
                    said[one] = answers(folder, one, tmp)
                    if said[one] != next(iter(said.values())) or [a[1] for a in said[one]] != [200, 200, 0]:
                        raise SystemExit(f"intel: the answers differ between processors, or aren't answers: {said}")
                did.append("consoled answers /v1/models and /admin/models, omxc too" + (", as on AMD" if AMD in said else ""))
            did.append(window(folder, cpu, name, tmp))
            if name == "omxplorer":
                did.append(letters(folder, cpu, tmp))
            print(f"intel: ok ({name_of_it}): " + "; ".join(did), flush=True)
    if not here:
        print("intel: imitated only: this machine has no Intel processor of its own")
    if not qemu:
        print("intel: on this processor only: no qemu-x86_64-static here, so nothing was imitated")


if __name__ == "__main__":
    main()

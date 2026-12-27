#!/usr/bin/env python3
"""The ui-toy-benchmark race on a Mac: omxcode against Rune and GPUI Kit, with the benchmark's own protocol (its
scripts/run_bench.py: 5 starts; 3 trials of 4 s after 1.5 s of warm-up) but interleaved, so a busy minute hits all three.

    python3 race.py OUT.json name=/path/to/binary …

Startup is timed from outside, from the launch to the first frame handed over, since each app starts its own clock later:
Rune's READY line comes as its first frame is encoded; omxcode's (MOJOUI_START_LOG) once its first picture is with the window
server; GPUI's READY comes at its next frame, up to one refresh (7 ms at 144 Hz) later. omxcode shows its first picture before
its main loop runs, the others from inside theirs, so `live_ms` is also kept: when the main loop runs and input is answered
(for the others that is READY too). Give all three the same packaging:
macOS takes ~35 ms longer to start an app bundle than a bare binary."""
import json, os, re, statistics, subprocess, sys, time

out, apps = sys.argv[1], [a.split("=", 1) for a in sys.argv[2:]]
FOOT = re.compile(r"Footprint:\s+([0-9.]+)\s*(KB|MB|GB)")


def trial(path, mode, warmup, duration, footprint=False):
    t0 = time.monotonic()
    p = subprocess.Popen([path, f"--mode={mode}", f"--warmup={warmup}", f"--duration={duration}"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=os.environ | {"MOJOUI_START_LOG": "1"})
    r, ready, live, fp = None, None, None, None
    for line in p.stdout:
        if line.startswith("START: the main loop is running"):
            live = (time.monotonic() - t0) * 1e3
        if line.startswith(("READY", "START: the first picture is with")) and ready is None:
            ready = (time.monotonic() - t0) * 1e3
        if footprint and fp is None and line.startswith(("READY", "START: the main loop is running")):  # (once it's live, before the measured
            time.sleep(0.5)  # seconds begin: `footprint` pauses the app while it looks, and nothing is read meanwhile)
            m = FOOT.search(subprocess.run(["footprint", str(p.pid)], capture_output=True, text=True).stdout)
            fp = float(m[1]) * {"KB": 1 / 1024, "MB": 1, "GB": 1024}[m[2]] if m else None
        if line.startswith("BENCH_RESULT="):
            r = json.loads(line.split("=", 1)[1])
    p.wait()
    if r is None:
        sys.exit(f"no result from {path} {mode}")
    return r | {"launch_ms": ready, "live_ms": live or ready, "footprint_mb": fp, "load": os.getloadavg()[0]}


def rounds(n, *args, **kw):
    got = {name: [] for name, _ in apps}
    for i in range(n):
        for name, path in apps[i % len(apps):] + apps[: i % len(apps)]:
            got[name].append(trial(path, *args, **kw))
            time.sleep(0.4)
    return got


def on_disk(path):
    """MB (1e6 bytes) of the whole .app the binary is in, or of the bare binary."""
    root = path.split(".app/")[0] + ".app" if ".app/" in path else path
    if os.path.isfile(root):
        return os.path.getsize(root) / 1e6
    return sum(os.lstat(os.path.join(d, f)).st_size for d, _, files in os.walk(root) for f in files) / 1e6


def med(rows, key):
    v = [r[key] for r in rows if r.get(key) is not None]
    return statistics.median(v) if v else float("nan")


def locked():
    return re.search(r'CGSSessionScreenIsLocked"\s*=\s*Yes', subprocess.run(["ioreg", "-n", "Root", "-d1"], capture_output=True, text=True).stdout) is not None


if locked():  # (no window can be seen: Rune then waits for ever, and nobody's times are what a person gets)
    sys.exit("the screen is locked: unlock the Mac first")
res = {"size_mb": {n: on_disk(p) for n, p in apps}, "startup": rounds(5, "idle", 0.3, 0.1)}
print("app MB:", {n: round(v, 1) for n, v in res["size_mb"].items()})
for n, rows in res["startup"].items():
    print(f"start  {n:8s} launch→picture {med(rows, 'launch_ms'):6.0f} ms   launch→live {med(rows, 'live_ms'):6.0f} ms   own clock {med(rows, 'first_frame_ms'):6.0f} ms   {[round(r['launch_ms']) for r in rows]}", flush=True)
for mode in ("idle", "grid", "meters", "stress"):
    res[mode] = rounds(3, mode, 1.5, 4.0, footprint=True)
    for n, rows in res[mode].items():
        print(f"{mode:6s} {n:8s} fps {med(rows, 'fps'):6.1f}  p50 {med(rows, 'frame_ms_p50'):6.2f}  p95 {med(rows, 'frame_ms_p95'):6.2f}  p99 {med(rows, 'frame_ms_p99'):6.2f} ms"
              f"  build {med(rows, 'build_us_p50'):6.0f} µs  cpu {med(rows, 'cpu_pct'):6.2f} %  footprint {med(rows, 'footprint_mb'):6.1f}  rss {med(rows, 'max_rss_mb'):6.1f} MB"
              f"  cpu runs {[round(r['cpu_pct'], 2) for r in rows]} load {max(r['load'] for r in rows):.1f}", flush=True)
if locked():
    sys.exit("the screen locked during the race: nothing kept")
json.dump(res, open(out, "w"), indent=1)

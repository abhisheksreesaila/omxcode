# mojoui.devicefile write and read back (goal 88 M1): run by docs/goals/88-check.py, `mojo run -I . tests/test_devicefile.mojo`.

from mojoui.devicefile import ensure_dir, write_text, write_file, read_text, read_bytes, data_dir
from mojoui.shared import environment
from mojoui.applog import log
from mojoui.libc import getpid


def check(name: String, ok: Bool, detail: String = "") -> Bool:
    print(("PASS " if ok else "FAIL ") + name + ("  " + detail if detail != "" else ""))
    return ok


def main() raises:
    var dir = "/tmp/mojoui-devicefile-" + String(getpid()) + "/a/b"
    var ok = check("ensure_dir makes parents", ensure_dir(dir))
    var path = dir + "/packing.txt"
    var text = String("passport=1\ncharger=0\nnaïve ✓\n")
    ok = check("write then read back", write_text(path, text) and read_text(path) == text, read_text(path)) and ok
    ok = check("a missing file reads empty", read_text(dir + "/nope.txt") == "" and len(read_bytes(dir + "/nope.txt")) == 0) and ok
    ok = check("an empty file reads empty", write_text(path, "") and read_text(path) == "") and ok
    var big = List[UInt8]()
    for i in range(65536 + 77):
        big.append(UInt8(i % 251))
    var back = read_bytes(path) if not write_file(path, Span(big)) else read_bytes(path)
    var same = len(back) == len(big)
    if same:
        for i in range(len(big)):
            if back[i] != big[i]:
                same = False
                break
    ok = check("64 KB and more, byte for byte", same, String(len(back)) + " bytes") and ok
    var d = data_dir("trips")
    var xdg = environment("XDG_DATA_HOME", "")
    var want = (xdg + "/trips") if xdg != "" else (environment("HOME", "") + "/.local/share/trips")
    ok = check("data_dir on Linux", d == want, d) and ok
    log("APPLOG: printed only on Linux (a % kept)")  # (no assertion: NSLog is Apple-only; goal 88 M4 reads it back from the Simulator's unified log)
    print("DEVICEFILE TESTS PASS" if ok else "DEVICEFILE TESTS FAIL")
    if not ok:
        raise Error("devicefile tests failed")

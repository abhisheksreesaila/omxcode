from std.os import getenv
from mojoui.dictation import Dictation
from mojoui.speech import FINAL, PARTIAL
from mojoui import libc
from mojoui.audio import load_wav


def main() raises:
    var ears = Dictation("", getenv("ENGINE", "analyzer:en-US"))
    if getenv("LOADWAV", "0") == "1":

        var samples = load_wav(getenv("CLIP", ""))
        print("loaded", len(samples))
    ears.source = "file:" + getenv("CLIP", "")
    print("start:", ears.start(), ears.why)
    for k in range(400):
        _ = libc.usleep(30_000)
        if k == 300:
            ears.stop()
            print("stopped")
        var evs = ears.tick()
        for e in evs:
            if e.kind == FINAL:
                print("final:", e.text)
            elif k % 20 == 0:
                print("partial:", e.text)
        if k > 300 and not ears.busy():
            break
    print("probe: ok", ears.why)

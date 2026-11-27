from std.os import getenv
from mojoui.audio import Microphone, load_wav, RATE
from mojoui.applespeech2 import analyzer_begin, analyzer_feed, analyzer_end, analyzer_poll, analyzer_free
from mojoui.speech import FINAL
from mojoui import libc


def main() raises:
    var wav = getenv("CLIP", "")
    var mode = getenv("MODE", "mic")
    if mode == "wavmic":
        var samples = load_wav(wav)
        print("loaded", len(samples))
        var m2 = Microphone("file:" + wav)
        m2.start()
        var since = 0
        for k in range(100):
            _ = libc.usleep(30_000)
            var got = m2.read(since)
            since += len(got)
            var junk = List[String]()
            for i in range(50):
                junk.append(String("x") * (i + 1))  # (allocations, as a poll's events would make)
        print("wavmic read", since)
        m2.stop()
    if mode == "replace":
        var m = Microphone("")
        print("made an unstarted mic")
        m = Microphone("file:" + wav)
        print("replaced it")
        m.start()
        _ = libc.usleep(300_000)
        print("read", len(m.read(0)))
        m.stop()
    if mode == "mic" or mode == "both":
        var mic = Microphone("file:" + wav)
        mic.start()
        print("mic failed:", mic.failed(), mic.why())
        var since = 0
        var a = analyzer_begin("en-US") if mode == "both" else (0, String(""))
        for k in range(150):
            _ = libc.usleep(30_000)
            var got = mic.read(since)
            since += len(got)
            if a[0] != 0:
                analyzer_feed(a[0], got)
                _ = analyzer_poll(a[0])
        print("mic read", since, "samples")
        mic.stop()
        if a[0] != 0:
            analyzer_end(a[0])
            for k in range(100):
                _ = libc.usleep(20_000)
                var p = analyzer_poll(a[0])
                for e in p[0]:
                    if e.kind == FINAL:
                        print("final:", e.text)
            analyzer_free(a[0])
    print("probe: ok")

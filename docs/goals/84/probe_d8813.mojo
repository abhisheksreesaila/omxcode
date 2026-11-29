# Goal 84: bisecting D-8813 (goal 82-c's test_dictation crashed in tcmalloc on the Mac with the analyzer engine).
# MODE: none | loadwav | readbytes | alloc (what the main thread does before the session); ENGINE as Dictation's.
from std.os import getenv
from std.ffi import external_call
from mojoui.dictation import Dictation
from mojoui.speech import FINAL, PARTIAL
from mojoui import libc
from mojoui.audio import load_wav, Microphone


def main() raises:
    var mode = getenv("MODE", "none")
    if getenv("ZONE", "0") == "1":  # (which allocator answers malloc(), and whose is a Mojo List's buffer)

        var probe = List[UInt8](length=64, fill=0)
        var z = external_call["malloc_default_zone", Int]()
        var zp = external_call["malloc_zone_from_ptr", Int](Int(probe.unsafe_ptr()))
        var m = external_call["malloc", Int](64)
        var zm = external_call["malloc_zone_from_ptr", Int](m)
        print("zone: default", z, external_call["malloc_get_zone_name", Int](z) != 0, "| a Mojo list's zone", zp, "| malloc()'s zone", zm, flush=True)
        external_call["free", NoneType](m)
        _ = len(probe)
    var clip = getenv("CLIP", "")
    var ears = Dictation("", getenv("ENGINE", "analyzer:en-US"))
    var keep = List[Float32]()
    if mode == "loadwav":
        keep = load_wav(clip)
    elif mode == "readbytes":
        with open(clip, "r") as f:
            var b = f.read_bytes()
            print("bytes", len(b))
    elif mode == "alloc":
        keep = List[Float32](length=400000, fill=0.5)
    elif mode == "grow":  # (load_wav's growth: appended one by one, no file)
        for i in range(81280):
            keep.append(Float32(i % 7) / 7.0)
    print("mode", mode, len(keep), flush=True)
    if getenv("ENGINE", "") == "mic":  # (no Swift at all: the file microphone alone, read as Dictation reads it)
        for round in range(Int(getenv("ROUNDS", "2"))):
            var mic = Microphone("file:" + clip)
            mic.start()
            var since = 0
            var got = 0
            for k in range(300):
                _ = libc.usleep(30_000)
                var part = mic.read(since)
                since += len(part)
                got += len(part)
                var copy = List[Float32]()
                for v in part:
                    copy.append(v)
            mic.stop()
            print("mic round", round, "samples", got, flush=True)
        print("probe: ok mic", len(keep))
        return
    for round in range(Int(getenv("ROUNDS", "2"))):
        ears.source = "file:" + clip
        print("start:", ears.start(), ears.why, flush=True)
        var finals = 0
        for k in range(600):
            _ = libc.usleep(30_000)
            if k == 250:
                ears.stop()
            var evs = ears.tick()
            for e in evs:
                if e.kind == FINAL and e.text != "":
                    finals += 1
                    print("final:", e.text, flush=True)
            if k > 250 and not ears.busy():
                break
        print("round", round, "finals", finals, flush=True)
    print("probe: ok", ears.why, len(keep))

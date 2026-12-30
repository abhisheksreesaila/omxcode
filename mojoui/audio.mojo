# mojoui.audio: the microphone (goal 43 M0). 16 kHz mono float samples from the system's sound server, captured on a
# thread of its own into a ring buffer; the caller (the UI thread) only ever reads what has arrived, so it never waits.
#
#   var mic = Microphone()                       # source: $MOJOUI_AUDIO_SOURCE if set, else the default input
#   mic.start()                                  # returns at once; capture runs on its own thread
#   var got = mic.read(since)                    # the samples since `since` (an absolute sample count) -> List[Float32]
#   mic.total(); mic.level(); mic.running(); mic.failed(); mic.stop()
#
# Linux: libpulse-simple (the PulseAudio API; PipeWire serves it through pipewire-pulse), opened with dlopen so neither
# `mojo run` nor a build needs a link flag. Web host (goal 72 M5): the same calls, but the samples are the browser's
# microphone, carried over the host's audio socket (mojoui.webaudio); a page that is open and tapped is the microphone.
# Mac (goal 82 M5): AVAudioEngine's input node, tapped; each buffer (the device's own rate, 44.1 or 48 kHz) is resampled
# to 16 kHz into the same ring, on the engine's audio thread, with the same stamps and level. macOS asks the person once
# for the microphone (System Settings → Privacy & Security → Microphone), for an app whose Info.plist says why
# (NSMicrophoneUsageDescription). iPhone: not built yet (start() marks the microphone failed with a reason).
# A recorded voice for a microphone (tests, demos, a checker that has no person; Linux and Mac): $MOJOUI_AUDIO_SOURCE (or Microphone(source))
# of the form `file:<a.wav>[@<seconds>][,<b.wav>[@<seconds>]…]` plays 16 kHz 16-bit mono files into the capture ring at
# their offsets from start(), in real time and mixed over silence, through the very same worker, stamps and level as the
# sound server's source (no PulseAudio needed). The ring runs on after the last file: an unattended app hears silence.
# Also here: load_wav (16-bit PCM .wav -> floats) and best_match (normalised cross-correlation at the best lag).

from std.atomic import Atomic
from std.ffi import external_call, c_int, OwnedDLHandle
from mojoui import libc
from std.memory.alloc import unsafe_alloc
from std.os import getenv
from std.sys import CompilationTarget
from std.math import sqrt, sin, cos
from mojoui.clock import now_ns
from mojoui.shared import get_shared

comptime RATE = 16000  # samples per second, mono
comptime CHUNK = 320  # samples per read from the sound server: 20 ms
comptime RING = RATE * 120  # the ring keeps the last two minutes

comptime _A = Atomic[Scalar[DType.int64]]
comptime _P = Pointer[Int64, MutUntrackedOrigin]
comptime W_STATE = 0  # 0 starting, 1 capturing, 2 stopped, -1 failed
comptime W_STOP = 1  # the reader asks the worker to stop
comptime W_TOTAL = 2  # samples written since start (absolute)
comptime W_LEVEL = 3  # the last chunk's RMS × 1e6
comptime W_ERR = 4  # the sound server's error code when it failed
comptime W_REFS = 5  # owners: the handle and the worker; the last one frees
comptime W_RING = 6  # the ring's address (Float32 × RING)
comptime W_SOURCE = 7  # a NUL-terminated copy of the source name, or 0 (default)
comptime W_TIME = 8  # now_ns() when the newest chunk landed
comptime W_SEQ = 9  # odd while the worker updates W_TIME and W_TOTAL together (a reader retries, for at most STAMP_WAIT_NS: captured_ns)
comptime W_WORDS = 10
# The web host's hub (mojoui.webaudio): one block of words per process, found through mojoui.shared. The browser's microphone
# is a set of capture words (the same layout, W_*), the speaker's words follow (mojoui.speaker's S_*), then the hub's own.
comptime SLOT_WEB_AUDIO = 89
comptime HUB_SPEAKER = W_WORDS  # the speaker's words start here (S_WORDS = 14)
comptime HUB_CTL = W_WORDS + 14
comptime H_MIC_WANT = 0  # 1 while an app has started its Microphone (the page opens its microphone)
comptime H_CLIENTS = 1  # pages with an audio socket
comptime H_WORDS = 4
comptime E_REFUSED = 101  # W_ERR when the page's microphone failed: the person said no
comptime E_NONE = 102  # ...no microphone found
comptime E_INSECURE = 103  # ...the page isn't allowed one (not https or localhost)
comptime STAMP_WAIT_NS = 2_000_000  # captured_ns stops retrying an odd W_SEQ after 2 ms (the writer's update is 3 stores)


def _word(words: Int, k: Int) -> _P:
    return _P(unsafe_from_address=words + 8 * k)


def _cstr(s: String) -> Int:
    """A NUL-terminated heap copy of s (the caller frees it)."""
    var n = s.byte_length()
    var p = unsafe_alloc[UInt8](n + 1)
    var src = s.unsafe_ptr()
    for i in range(n):
        p[i] = src[i]
    p[n] = 0
    return Int(p)


def _free_bytes(addr: Int):
    if addr != 0:
        Pointer[UInt8, MutUntrackedOrigin](unsafe_from_address=addr).unsafe_free()


def dl_call[T: RegisterPassable = Int, *A: AnyType](lib: Int, name: String, *args: *A) raises -> T:
    """Calls a C function found at run time in `lib` (0: anywhere in the process)."""
    var n = name
    var addr = external_call["dlsym", Int](lib, n.as_c_string_span())
    if addr == 0:
        raise Error("no symbol " + name)
    var raw = Pointer[NoneType, MutUntrackedOrigin](unsafe_from_address=addr)
    var f = Pointer(to=raw).unsafe_bitcast[def(*a: *A) thin abi("C") -> T]()[]
    return f(*args)


def _release(words: Int):
    if _A.fetch_add(_word(words, W_REFS), -1) == 1:
        Pointer[Float32, MutUntrackedOrigin](unsafe_from_address=Int(_A.load(_word(words, W_RING)))).unsafe_free()
        _free_bytes(Int(_A.load(_word(words, W_SOURCE))))
        _P(unsafe_from_address=words).unsafe_free()


def _source_text(words: Int) -> String:
    var addr = Int(_A.load(_word(words, W_SOURCE)))
    var out = String("")
    if addr == 0:
        return out^
    var p = Pointer[UInt8, MutUntrackedOrigin](unsafe_from_address=addr)
    var k = 0
    while p[k] != 0:
        out += chr(Int(p[k]))
        k += 1
    return out^


def _capture_files(words: Int, spec: String) raises:
    """The `file:` source: the recorded files, each from its offset, paced like a live source (20 ms a chunk)."""
    var files = List[List[Float32]]()
    var starts = List[Int]()
    for part in spec.split(","):
        var item = String(part)
        var at = item.rfind("@").or_else(-1)
        var path = String(item[byte = :at]) if at >= 0 else item
        var secs = Float64(String(item[byte = at + 1 :])) if at >= 0 else 0.0
        files.append(load_wav(path))
        starts.append(Int(secs * Float64(RATE)))
    _A.store(_word(words, W_STATE), 1)
    var ring = Pointer[Float32, MutUntrackedOrigin](unsafe_from_address=Int(_A.load(_word(words, W_RING))))
    var t0 = now_ns()
    var k = 0
    while _A.load(_word(words, W_STOP)) == 0:
        var due = t0 + (k + 1) * (CHUNK * 1_000_000_000 // RATE)
        while now_ns() < due:
            _ = libc.usleep(1000)
        var total = Int(_A.load(_word(words, W_TOTAL)))
        var sq = Float64(0)
        for i in range(CHUNK):
            var v = Float32(0)
            for f in range(len(files)):
                var j = total + i - starts[f]
                if j >= 0 and j < len(files[f]):
                    v += files[f][j]
            ring.unsafe_offset((total + i) % RING)[] = v
            sq += Float64(v) * Float64(v)
        _A.store(_word(words, W_LEVEL), Int64(sqrt(sq / CHUNK) * 1e6))
        _ = _A.fetch_add(_word(words, W_SEQ), 1)
        _A.store(_word(words, W_TIME), Int64(now_ns()))
        _A.store(_word(words, W_TOTAL), Int64(total + CHUNK))
        _ = _A.fetch_add(_word(words, W_SEQ), 1)
        k += 1


def _capture(words: Int) raises:
    """The worker: open a record stream, then read 20 ms at a time into the ring until asked to stop."""
    var source = _source_text(words)
    if source.startswith("file:"):
        _capture_files(words, String(source[byte = 5 :]))
        return
    var handle = OwnedDLHandle("libpulse-simple.so.0")  # (the standard library's dlopen: see gtk_webview, D-1413)
    var lib = 0  # (RTLD_GLOBAL: its symbols are found anywhere while `handle` holds it)
    var spec = unsafe_alloc[Int32](4)  # pa_sample_spec { int32 format; uint32 rate; uint8 channels }
    spec[0] = 5  # PA_SAMPLE_FLOAT32LE
    spec[1] = RATE
    spec[2] = 1
    spec[3] = 0
    var attr = unsafe_alloc[UInt32](5)  # pa_buffer_attr: maxlength, tlength, prebuf, minreq, fragsize
    for i in range(4):
        attr[i] = UInt32(0xFFFFFFFF)
    attr[4] = UInt32(CHUNK * 4)  # fragments of 20 ms, so samples arrive as they're spoken
    var err = unsafe_alloc[Int32](1)
    err[0] = 0
    var name = _cstr("mojoui")
    var stream = _cstr("microphone")
    var s = dl_call[Int](lib, "pa_simple_new",
        Int(0), name, c_int(2), Int(_A.load(_word(words, W_SOURCE))), stream, Int(spec), Int(0), Int(attr), Int(err))
    _free_bytes(name)
    _free_bytes(stream)
    spec.unsafe_free()
    attr.unsafe_free()
    if s == 0:
        _A.store(_word(words, W_ERR), Int64(err[0]))
        err.unsafe_free()
        raise Error("pa_simple_new failed")
    _A.store(_word(words, W_STATE), 1)
    var ring = Pointer[Float32, MutUntrackedOrigin](unsafe_from_address=Int(_A.load(_word(words, W_RING))))
    var buf = unsafe_alloc[Float32](CHUNK)
    var lost = False
    while _A.load(_word(words, W_STOP)) == 0:
        if dl_call[c_int](lib, "pa_simple_read", s, Int(buf), CHUNK * 4, Int(err)) < 0:
            _A.store(_word(words, W_ERR), Int64(err[0]))  # (the server died, the source went away, we were killed)
            lost = True
            break
        var total = Int(_A.load(_word(words, W_TOTAL)))
        var sq = Float64(0)
        for i in range(CHUNK):
            var v = buf[i]
            ring.unsafe_offset((total + i) % RING)[] = v
            sq += Float64(v) * Float64(v)
        _A.store(_word(words, W_LEVEL), Int64(sqrt(sq / CHUNK) * 1e6))
        _ = _A.fetch_add(_word(words, W_SEQ), 1)  # (odd: time and total are changing)
        _A.store(_word(words, W_TIME), Int64(now_ns()))
        _A.store(_word(words, W_TOTAL), Int64(total + CHUNK))  # (after the samples: a reader sees all of them)
        _ = _A.fetch_add(_word(words, W_SEQ), 1)
    dl_call[NoneType](lib, "pa_simple_free", s)
    _ = handle.check_symbol("pa_simple_free")  # (keeps the library loaded until here)
    buf.unsafe_free()
    err.unsafe_free()
    if lost:
        raise Error("pa_simple_read failed")  # (_entry marks the microphone failed: failed() and why() say so)


def _entry(p: libc.ThreadArg) -> libc.ThreadArg:
    var arg = Int(p)
    try:
        _capture(arg)
        _A.store(_word(arg, W_STATE), 2)
    except:
        _A.store(_word(arg, W_STATE), -1)
    _release(arg)
    return libc.null_arg()


struct Microphone(Movable):
    """One capture stream. Dropping it stops the worker (which frees what it holds when its last read returns)."""

    var words: Int
    var source: String
    var started: Bool
    var reason: String  # why it failed, in words (empty while fine)
    var web: Bool  # the browser's microphone (the web host's hub): `words` are the hub's, and total() counts from base
    var base: Int  # the hub's sample count when this microphone started
    var engine: Int  # macOS: the AVAudioEngine (0 when none)

    def __init__(out self, source: String = ""):
        self.source = source if source.byte_length() > 0 else getenv("MOJOUI_AUDIO_SOURCE", "")
        self.words = 0
        self.started = False
        self.reason = ""
        self.web = False
        self.base = 0
        self.engine = 0

    def start(mut self):
        """Starts capture on its own thread and returns at once. Safe to call once; samples arrive through read()."""
        if self.started:
            return
        self.started = True
        var hub = get_shared(SLOT_WEB_AUDIO)
        if hub != 0:  # the web host: the page's microphone, not the sound server's
            self.web = True
            self.words = hub
            self.base = Int(_A.load(_word(hub, W_TOTAL)))
            _A.store(_word(hub, W_ERR), 0)
            if Int(_A.load(_word(hub, W_STATE))) != 1:
                _A.store(_word(hub, W_STATE), 0)
            _A.store(_word(hub + 8 * HUB_CTL, H_MIC_WANT), 1)
            return
        comptime if not CompilationTarget.is_linux() and not CompilationTarget.is_macos():
            self.reason = "no microphone on this host yet"
        else:
            var words = unsafe_alloc[Int64](W_WORDS)
            for k in range(W_WORDS):
                _A.store(_word(Int(words), k), 0)
            _A.store(_word(Int(words), W_REFS), 2)
            var ring = unsafe_alloc[Float32](RING)
            _A.store(_word(Int(words), W_RING), Int64(Int(ring)))
            if self.source.byte_length() > 0:
                _A.store(_word(Int(words), W_SOURCE), Int64(_cstr(self.source)))
            self.words = Int(words)
            comptime if CompilationTarget.is_macos():
                if not self.source.startswith("file:"):
                    var why = _mac_start(self)
                    if why != "":
                        _A.store(_word(Int(words), W_STATE), -1)
                        _release(Int(words))  # (the worker's share: there is no worker)
                        self.reason = why
                    else:
                        _ = _A.fetch_add(_word(Int(words), W_REFS), -1)  # (no worker: the tap's words are the handle's to free)
                    return
            var tid = List[Int](length=1, fill=0)
            var rc = libc.pthread_create[_entry](Int(words), Int(tid.unsafe_ptr()))
            if rc != 0:
                _A.store(_word(Int(words), W_STATE), -1)
                _release(Int(words))
                self.reason = "no thread for the microphone"
            else:
                _ = libc.pthread_detach(tid[0])

    def _state(self) -> Int:
        return Int(_A.load(_word(self.words, W_STATE))) if self.words != 0 else (-1 if self.reason else 0)

    def running(self) -> Bool:
        return self._state() == 1

    def failed(self) -> Bool:
        return self._state() == -1

    def why(self) -> String:
        """Why it failed, in words."""
        if self.reason:
            return self.reason
        if self.web and self._state() == -1:
            var c = Int(_A.load(_word(self.words, W_ERR)))
            if c == E_REFUSED:
                return "the browser's microphone was refused: allow it for this page"
            if c == E_INSECURE:
                return "this page isn't allowed a microphone: open it over https (or on localhost)"
            return "the browser found no microphone"
        if self.words != 0 and self._state() == -1:
            var e = Int(_A.load(_word(self.words, W_ERR)))
            if self.total() > 0:
                return ("capture stopped: the sound server ended the stream (error " + String(e) + "; source '" + self.source
                        + "'; the server stopped, the source went away or the stream was killed)")
            return "the sound server refused the stream (error " + String(e) + "; source '" + self.source + "')"
        return ""

    def total(self) -> Int:
        """Samples captured since start()."""
        return Int(_A.load(_word(self.words, W_TOTAL))) - self.base if self.words != 0 else 0

    def captured_ns(self, index: Int) -> Int:
        """When sample `index` (absolute) was captured, on now_ns()'s clock (from when its 20 ms chunk landed)."""
        if self.words == 0:
            return 0
        var t = 0
        var total = 0
        var paired = False
        var give_up = 0
        while not paired:  # the newest chunk's time and the total it brought, read as one pair (W_SEQ even and unchanged)
            var seq = Int(_A.load(_word(self.words, W_SEQ)))
            t = Int(_A.load(_word(self.words, W_TIME)))
            total = Int(_A.load(_word(self.words, W_TOTAL)))
            paired = seq % 2 == 0 and Int(_A.load(_word(self.words, W_SEQ))) == seq
            if not paired:  # bounded: a writer stuck mid-update (it died, or it was descheduled) can't hang the caller
                var now = now_ns()
                if give_up == 0:
                    give_up = now + STAMP_WAIT_NS
                elif now >= give_up:
                    break  # (the unpaired values are off by one 20 ms chunk at most; clamped to now below)
        var at = t - ((total - 1 - index - self.base) * 1_000_000_000) // RATE
        return at if paired else min(at, now_ns())

    def level(self) -> Float64:
        """The last 20 ms's loudness (RMS, 0..1)."""
        return Float64(_A.load(_word(self.words, W_LEVEL))) / 1e6 if self.words != 0 else 0.0

    def read(self, since: Int) -> List[Float32]:
        """The samples from absolute index `since` to now (at most the ring's two minutes). Never waits."""
        var out = List[Float32]()
        if self.words == 0:
            return out^
        var total = self.total() + self.base  # (absolute, in the ring's own count)
        var start = max(since + self.base, total - RING)
        if start >= total:
            return out^
        out.reserve(total - start)
        var ring = Pointer[Float32, MutUntrackedOrigin](unsafe_from_address=Int(_A.load(_word(self.words, W_RING))))
        for i in range(start, total):
            out.append(ring.unsafe_offset(i % RING)[])
        return out^

    def stop(mut self):
        """Asks the worker to stop (it does after its current 20 ms read). Never waits."""
        if self.web:
            _A.store(_word(self.words + 8 * HUB_CTL, H_MIC_WANT), 0)
            if Int(_A.load(_word(self.words, W_STATE))) == 1:
                _A.store(_word(self.words, W_STATE), 2)
        elif self.words != 0:
            _A.store(_word(self.words, W_STOP), 1)
            comptime if CompilationTarget.is_macos():
                if self.engine != 0:
                    _mac_stop(self.engine)
                    self.engine = 0
                    if Int(_A.load(_word(self.words, W_STATE))) == 1:
                        _A.store(_word(self.words, W_STATE), 2)

    def __deinit__(deinit self):
        if self.web:  # (the hub's words are the process's: nothing to free)
            _A.store(_word(self.words + 8 * HUB_CTL, H_MIC_WANT), 0)
            if Int(_A.load(_word(self.words, W_STATE))) == 1:
                _A.store(_word(self.words, W_STATE), 2)
        elif self.words != 0:
            _A.store(_word(self.words, W_STOP), 1)
            comptime if CompilationTarget.is_macos():
                if self.engine != 0:
                    _mac_stop(self.engine)  # (synchronous: the engine has stopped and the tap is gone when it returns)
            _release(self.words)


def _mac_tap(block: Int, buffer: Int, when: Int) abi("C"):
    """AVAudioEngine's tap (its audio thread): the buffer's first channel, resampled to 16 kHz, into the ring."""
    comptime if CompilationTarget.is_macos():
        from mojoui.hosts.objc import msg, block_data
        var words = block_data(block)
        if _A.load(_word(words, W_STOP)) != 0:
            return
        var sr = msg[Float64](msg(buffer, "format"), "sampleRate")
        var n = Int(msg[UInt32](buffer, "frameLength"))
        var channels = msg(buffer, "floatChannelData")
        if n <= 0 or channels == 0 or sr <= 0:
            return
        var ch0 = Pointer[Int, MutUntrackedOrigin](unsafe_from_address=channels)[]
        var out_n = Int(Float64(n) * Float64(RATE) / sr + 0.5)
        var ring = Pointer[Float32, MutUntrackedOrigin](unsafe_from_address=Int(_A.load(_word(words, W_RING))))
        var total = Int(_A.load(_word(words, W_TOTAL)))
        var sq = Float64(0)
        for i in range(out_n):
            var x = Float64(i) * sr / Float64(RATE)
            var j = Int(x)
            var f = Float32(x - Float64(j))
            var a = Pointer[Float32, MutUntrackedOrigin](unsafe_from_address=ch0 + 4 * min(j, n - 1))[]
            var b = Pointer[Float32, MutUntrackedOrigin](unsafe_from_address=ch0 + 4 * min(j + 1, n - 1))[]
            var v = a + (b - a) * f
            ring.unsafe_offset((total + i) % RING)[] = v
            sq += Float64(v) * Float64(v)
        _A.store(_word(words, W_LEVEL), Int64(sqrt(sq / Float64(max(out_n, 1))) * 1e6))
        _ = _A.fetch_add(_word(words, W_SEQ), 1)
        _A.store(_word(words, W_TIME), Int64(now_ns()))
        _A.store(_word(words, W_TOTAL), Int64(total + out_n))
        _ = _A.fetch_add(_word(words, W_SEQ), 1)
        _A.store(_word(words, W_STATE), 1)


def _mac_start(mut mic: Microphone) -> String:
    """AVAudioEngine with a tap on its input node; "" when it runs, else why not."""
    comptime if CompilationTarget.is_macos():
        from mojoui.hosts.objc import cls, msg, data_block, pool_push
        from mojoui.hosts.apple_canvas import cfunc
        for name in ["AVFAudio", "AVFoundation"]:
            var path = "/System/Library/Frameworks/" + name + ".framework/" + name
            var c = path.as_c_string_span()
            _ = cfunc("dlopen", Int(c.ptr()), Int32(2 | 8))
            _ = c
            _ = path.byte_length()
        var pool = pool_push()
        var status = msg(cls("AVCaptureDevice"), "authorizationStatusForMediaType:", _ns_media_audio())  # 0 not determined, 1 restricted, 2 denied, 3 authorized
        if status == 1 or status == 2:
            _ = cfunc("objc_autoreleasePoolPop", pool)
            return "the microphone is turned off for this app (System Settings → Privacy & Security → Microphone)"
        var engine = msg(msg(cls("AVAudioEngine"), "alloc"), "init")
        var input = msg(engine, "inputNode")
        var fmt = msg(input, "outputFormatForBus:", 0)
        if input == 0 or fmt == 0 or msg[Float64](fmt, "sampleRate") <= 0:
            _ = cfunc("objc_autoreleasePoolPop", pool)
            return "no microphone on this Mac"
        _ = msg(input, "installTapOnBus:bufferSize:format:block:", 0, UInt32(1600), fmt, data_block(_mac_tap, "v24@?0@8@16", mic.words))
        _ = msg(engine, "prepare")
        var err = List[Int](length=1, fill=0)
        var ok = msg[Int8](engine, "startAndReturnError:", Int(err.unsafe_ptr()))
        _ = cfunc("objc_autoreleasePoolPop", pool)
        if ok == 0:
            _ = msg(input, "removeTapOnBus:", 0)
            return "the microphone didn't start (error " + (String(msg(err[0], "code")) if err[0] != 0 else "?") + "; is it allowed for this app?)"
        mic.engine = engine
        return ""
    else:
        return "no AVAudioEngine here"


def _ns_media_audio() -> Int:
    """AVMediaTypeAudio ("soun"), the constant's own NSString."""
    comptime if CompilationTarget.is_macos():
        from mojoui.hosts.apple_canvas import cfunc
        var name = String("AVMediaTypeAudio")
        var addr = cfunc("dlsym", -2, Int(name.as_c_string_span().ptr()))
        _ = name.byte_length()
        return Pointer[Int, MutUntrackedOrigin](unsafe_from_address=addr)[] if addr != 0 else 0
    else:
        return 0


def _mac_stop(engine: Int):
    comptime if CompilationTarget.is_macos():
        from mojoui.hosts.objc import msg
        _ = msg(msg(engine, "inputNode"), "removeTapOnBus:", 0)
        _ = msg(engine, "stop")
        _ = msg(engine, "release")


def load_wav(path: String) raises -> List[Float32]:
    """A 16-bit PCM .wav's samples as floats in -1..1 (first channel; the file's own rate: callers use 16 kHz files)."""
    var b: List[UInt8]
    with open(path, "r") as f:
        b = f.read_bytes()
    if len(b) < 44 or Int(b[0]) != ord("R") or Int(b[8]) != ord("W"):
        raise Error("not a .wav: " + path)
    var channels = Int(b[22]) | (Int(b[23]) << 8)
    var k = 12
    while k + 8 <= len(b):
        var size = Int(b[k + 4]) | (Int(b[k + 5]) << 8) | (Int(b[k + 6]) << 16) | (Int(b[k + 7]) << 24)
        if Int(b[k]) == ord("d") and Int(b[k + 1]) == ord("a") and Int(b[k + 2]) == ord("t") and Int(b[k + 3]) == ord("a"):
            var out = List[Float32]()
            var step = 2 * max(channels, 1)
            var i = k + 8
            var end = min(k + 8 + size, len(b))
            while i + 1 < end:
                var v = Int(b[i]) | (Int(b[i + 1]) << 8)
                if v >= 32768:
                    v -= 65536
                out.append(Float32(v) / 32768.0)
                i += step
            return out^
        k += 8 + size + (size & 1)
    raise Error("no data chunk in " + path)


def _ncc(rec: List[Float32], want: List[Float32], lag: Int) -> Float64:
    var xy = Float64(0)
    var xx = Float64(0)
    var yy = Float64(0)
    for i in range(len(want)):
        var j = i + lag
        if j < 0 or j >= len(rec):
            continue
        var x = Float64(rec[j])
        var y = Float64(want[i])
        xy += x * y
        xx += x * x
        yy += y * y
    if xx == 0 or yy == 0:
        return 0.0
    return xy / sqrt(xx * yy)


def best_match(rec: List[Float32], want: List[Float32]) -> Tuple[Float64, Int]:
    """How well `want` appears in `rec`: the normalised cross-correlation at the best lag (1.0 = identical up to volume),
    and that lag in samples. Coarse search on 10 ms loudness envelopes, then sample by sample around the best one."""
    comptime HOP = 160
    var er = List[Float64]()
    var ef = List[Float64]()
    for i in range(len(rec) // HOP):
        var s = Float64(0)
        for j in range(HOP):
            s += abs(Float64(rec[i * HOP + j]))
        er.append(s)
    for i in range(len(want) // HOP):
        var s = Float64(0)
        for j in range(HOP):
            s += abs(Float64(want[i * HOP + j]))
        ef.append(s)
    var best_env = Float64(-1)
    var coarse = 0
    for lag in range(len(er) - len(ef) + 1):
        var s = Float64(0)
        var n = Float64(0)
        for i in range(len(ef)):
            s += er[lag + i] * ef[i]
            n += er[lag + i] * er[lag + i]
        var c = s / sqrt(n) if n > 0 else 0.0
        if c > best_env:
            best_env = c
            coarse = lag
    var best = Float64(-2)
    var at = 0
    for lag in range(coarse * HOP - 2 * HOP, coarse * HOP + 2 * HOP + 1):
        var c = _ncc(rec, want, lag)
        if c > best:
            best = c
            at = lag
    return (best, at)


def resample(x: List[Float32], src: Int, dst: Int) -> List[Float32]:
    """`x` at `src` samples/s as `dst` samples/s: a Hann-windowed sinc, 16 taps each side (wider when it filters down), so
    24 kHz speech goes to 16 kHz for a recogniser (or to a speaker's own rate) without folding the top octave back in."""
    var out = List[Float32]()
    if src == dst or src <= 0 or dst <= 0:
        out.extend(x.copy())
        return out^
    comptime HALF = 16
    comptime Q = 256  # kernel table steps per input sample
    var cutoff = Float64(1) if dst >= src else Float64(dst) / Float64(src)
    var width = Float64(HALF) / cutoff
    var table = List[Float64](length=Int(width * Float64(Q)) + 2, fill=0.0)
    var pi = Float64(3.141592653589793)
    for k in range(len(table)):
        var d = Float64(k) / Float64(Q)
        var s = cutoff
        if d > 0:
            s = sin(pi * d * cutoff) / (pi * d)
        table[k] = s * (0.5 + 0.5 * cos(pi * d / width)) if d < width else 0.0
    var step = Float64(src) / Float64(dst)
    var n_out = (len(x) * dst) // src
    out.reserve(n_out)
    var n = len(x)
    for i in range(n_out):
        var c = Float64(i) * step
        var lo = max(0, Int(c - width) + 1)
        var hi = min(n - 1, Int(c + width))
        var acc = Float64(0)
        for j in range(lo, hi + 1):
            acc += Float64(x[j]) * table[Int(abs(Float64(j) - c) * Float64(Q))]
        out.append(Float32(acc))
    return out^

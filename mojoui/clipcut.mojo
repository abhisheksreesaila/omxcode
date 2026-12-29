# mojoui.clipcut: a part of a long video as a small file of its own (robotics round 2, L1). A LeRobot dataset packs many episodes
# into one video file, often as AV1 with few key frames: the part a person picks is cut once (ffmpeg; H.264, a key frame every 15
# frames, no sound), kept in this person's cache, and plays from 0 like any clip: it seeks fast and any player shows it.
#
#   if can_cut(source): …                            # source: "…/file-000.mp4#t=10.9,21.6" (mojoui.mediaspan), a path or an https address
#   kept_clip(source)                                # the clip cut before, or ""
#   var c = begin_cut(source)                        # ffmpeg starts; c.finish(ctl) waits for it (a cancelled job stops it) → the clip's path
#
# An address is read by HTTP range: only the part's own bytes (and the file's index) cross the network.
# The cache holds MOST_BYTES: the clips cut longest ago go first. It's safe to delete. A clip takes CLIP_MOST at most: a longer
# part, or a file made to fill the disk, plays where it lies. ffmpeg reads the source as a container (PART_FORMATS), never as a list
# of other files or addresses.

from omxcore import JobCtl
from std.os import listdir, stat
from mojoui import libc
from mojoui.clock import now_ns
from mojoui.files import age_s, file_exists, file_size, keep_under, private_dir
from mojoui.hash import sha256_hex
from mojoui.mediaspan import media_span, PART_FORMATS
from mojoui.process import Process, file_tail
from mojoui.shared import environment

comptime MOST_BYTES = 512 << 20
comptime CLIP_MOST = 256 << 20  # (about six minutes at 720p)
comptime STALE_S = 3600  # a cut's own files this old were left by a process that ended
comptime LONGEST_S = 1800.0  # a longer part isn't an episode: it plays where it lies
comptime KEY_EVERY = "15"  # frames between key frames: a seek decodes 15 at most


def cache_home() -> String:
    """omxplorer's own cache folder: $XDG_CACHE_HOME, else ~/.cache, then /omxplorer. Everything in it can be made again."""
    var base = environment("XDG_CACHE_HOME")
    if not base.startswith("/"):
        base = environment("HOME", ".") + "/.cache"
    return base + "/omxplorer"


def clips_dir() -> String:
    return cache_home() + "/clips"


def is_address(path: String) -> Bool:
    return path.startswith("https://") or path.startswith("http://")


def _is_test_hub(path: String) -> Bool:
    """An http address on the stand-in Hub a test names (MOJOUI_HF_BASE)."""
    var base = environment("MOJOUI_HF_BASE")
    return base.startswith("http://") and path.startswith(String(base.rstrip("/")) + "/")


def can_cut(source: String) -> Bool:
    """A part (with an end, no longer than LONGEST_S) of a file named from the root, or at an https address (plain http: a test's own
    server only). Never a name with a control character in it, nor an address with a space (a folder on disk may have one)."""
    var s = media_span(source)
    var least = 33 if is_address(s.file) else 32
    for b in s.file.as_bytes():
        if Int(b) < least or Int(b) == 127:
            return False
    return s.end > s.start and s.end - s.start <= LONGEST_S and (s.file.startswith("/") or s.file.startswith("https://") or _is_test_hub(s.file))


def clip_path(source: String) -> String:
    """Where the part's clip is kept: a name for the file (its size and time too: a file replaced is another file) and the part."""
    var s = media_span(source)
    var id = s.file
    if not is_address(s.file):
        try:
            var st = stat(s.file)
            id += "|" + String(Int(st.st_size)) + "|" + String(Int(st.st_mtimespec.as_nanoseconds()))
        except:
            pass
    return clips_dir() + "/" + String(sha256_hex(id + "|" + String(s.start) + "|" + String(s.end))[byte=:24]) + ".mp4"


def kept_clip(source: String) -> String:
    """The part's clip when it has been cut before, else ""."""
    if not can_cut(source):
        return ""
    var p = clip_path(source)
    return p if file_exists(p) else String("")


struct ClipCut(Movable):
    """ffmpeg cutting one part."""

    var path: String  # where the clip will be
    var temp: String
    var log: String
    var process: Process
    var started_ns: Int
    var most: Int  # bytes ffmpeg stops at

    def __init__(out self, path: String, temp: String, log: String, var process: Process, most: Int = CLIP_MOST):
        self.path = path
        self.temp = temp
        self.log = log
        self.process = process^
        self.started_ns = now_ns()
        self.most = most

    def finish(mut self, ctl: JobCtl = JobCtl()) raises -> String:
        """Waits for ffmpeg, and puts the clip in its place; raises when ffmpeg couldn't, or the job was cancelled (ffmpeg is stopped)."""
        try:
            while self.process.running():
                ctl.check()
                _ = libc.poll(0, 0, 4)
            if self.process.exit_code() != 0:
                raise Error("ffmpeg: " + _last_line(file_tail(self.log)))
            if not file_exists(self.temp) or file_size(self.temp) < 1024:  # (a part past the file's end: a header and no picture)
                raise Error("ffmpeg found no picture there")
            if file_size(self.temp) + min(self.most // 8, 1 << 20) >= self.most:  # (ffmpeg stopped there: the end is missing)
                raise Error("the clip would be larger than " + String(self.most >> 20) + " MB")
            if libc.rename(self.temp, self.path) != 0:
                raise Error("can't keep the clip in " + clips_dir())
        except e:
            _ = self.process.stop(500)
            _ = libc.unlink(self.temp)
            _ = libc.unlink(self.log)
            raise e^
        _ = libc.unlink(self.log)
        _ = keep_under(clips_dir(), ".mp4", MOST_BYTES, self.path)
        return self.path


def _last_line(text: String) -> String:
    var t = String(text.strip())
    return String(t[byte = t.rfind("\n") + 1 :]) if t != "" else String("it stopped without a word")


def _certificates() -> String:
    """The authorities this machine trusts, one file ("": ffmpeg's own way)."""
    for p in [environment("SSL_CERT_FILE"), String("/etc/ssl/certs/ca-certificates.crt"), String("/etc/pki/tls/certs/ca-bundle.crt"), String("/etc/ssl/cert.pem")]:
        if p != "" and file_exists(p):
            return p
    return ""


def _clean_stale():
    """A cut's picture file and log that a process left behind when it ended."""
    try:
        for name in listdir(clips_dir()):
            var f = String(name)
            if (f.endswith(".part") or f.endswith(".log")) and age_s(clips_dir() + "/" + f) >= STALE_S:
                _ = libc.unlink(clips_dir() + "/" + f)
    except:
        pass


def begin_cut(source: String, most: Int = CLIP_MOST) raises -> ClipCut:
    """Starts ffmpeg on the part (raises where there's no ffmpeg: play the part where it lies). `most`: the clip's bytes at most."""
    if not can_cut(source):
        raise Error("not a part of a video")
    if not private_dir(clips_dir()):
        raise Error("can't write in " + clips_dir())
    _clean_stale()
    var s = media_span(source)
    if not is_address(s.file) and not file_exists(s.file):  # (a pipe nobody writes to would hold ffmpeg)
        raise Error("No such file: " + s.file)
    var path = clip_path(source)
    var stem = String(path[byte = : path.byte_length() - 4]) + "-" + String(libc.getpid()) + "-" + String(now_ns())
    var argv: List[String] = ["ffmpeg", "-nostdin", "-y", "-loglevel", "error"]
    if is_address(s.file):
        # (a redirect obeys the whitelist too: from https it leads to https or nowhere)
        argv.extend(["-protocol_whitelist", "https,tls,tcp" if s.file.startswith("https://") else "http,tcp", "-rw_timeout", "20000000"])  # (a stalled server ends the cut: 20 s)
        if s.file.startswith("https://"):  # (an ffmpeg before 8 doesn't look at the certificate unless it's told to)
            argv.extend(["-tls_verify", "1"])
            var known = _certificates()
            if known != "":
                argv.extend(["-ca_file", known])
    else:
        argv.extend(["-protocol_whitelist", "file"])
    argv.extend(["-format_whitelist", PART_FORMATS])
    # (a hair before the part's first picture: a time written to the microsecond may fall just after it)
    argv.extend(["-ss", String(max(s.start - 0.001, 0.0)), "-i", s.file, "-t", String(s.end - s.start), "-map", "0:v:0", "-c:v", "libx264", "-preset", "ultrafast", "-crf", "21",
                 "-g", KEY_EVERY, "-pix_fmt", "yuv420p", "-an", "-movflags", "+faststart", "-threads", "2", "-fs", String(most), "-f", "mp4", stem + ".part"])  # (not an .mp4 yet: another window's keep_under passes it by)
    return ClipCut(path, stem + ".part", stem + ".log", Process.start(argv, stem + ".log"), most)

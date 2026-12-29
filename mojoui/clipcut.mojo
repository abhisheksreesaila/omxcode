# mojoui.clipcut: a part of a long video as a small file of its own (robotics round 2, L1). A LeRobot dataset packs many episodes
# into one video file, often as AV1 with few key frames: the part a person picks is cut once (ffmpeg; H.264, a key frame every 15
# frames, no sound), kept in this person's cache, and plays from 0 like any clip: it seeks fast and any player shows it.
#
#   if can_cut(source): …                            # source: "…/file-000.mp4#t=10.9,21.6" (mojoui.mediaspan), a path or an http(s) address
#   kept_clip(source)                                # the clip cut before, or ""
#   var c = begin_cut(source)                        # ffmpeg starts; c.finish(ctl) waits for it (a cancelled job stops it) → the clip's path
#
# An address is read by HTTP range: only the part's own bytes (and the file's index) cross the network.
# The cache holds MOST_BYTES: the clips cut longest ago go first. It's safe to delete.

from omxcore import JobCtl
from std.os import stat
from mojoui import libc
from mojoui.clock import now_ns
from mojoui.files import file_exists, file_size, keep_under, private_dir
from mojoui.hash import sha256_hex
from mojoui.mediaspan import media_span
from mojoui.process import Process, file_tail
from mojoui.shared import environment

comptime MOST_BYTES = 512 << 20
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


def can_cut(source: String) -> Bool:
    """A part (with an end, no longer than LONGEST_S) of a file named from the root, or at an http(s) address."""
    var s = media_span(source)
    return s.end > s.start and s.end - s.start <= LONGEST_S and (s.file.startswith("/") or is_address(s.file))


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

    def __init__(out self, path: String, temp: String, log: String, var process: Process):
        self.path = path
        self.temp = temp
        self.log = log
        self.process = process^
        self.started_ns = now_ns()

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
            if libc.rename(self.temp, self.path) != 0:
                raise Error("can't keep the clip in " + clips_dir())
        except e:
            _ = self.process.stop(500)
            _ = libc.unlink(self.temp)
            _ = libc.unlink(self.log)
            raise e^
        _ = libc.unlink(self.log)
        _ = keep_under(clips_dir(), ".mp4", MOST_BYTES)
        return self.path


def _last_line(text: String) -> String:
    var t = String(text.strip())
    return String(t[byte = t.rfind("\n") + 1 :]) if t != "" else String("it stopped without a word")


def begin_cut(source: String) raises -> ClipCut:
    """Starts ffmpeg on the part (raises where there's no ffmpeg: play the part where it lies)."""
    if not can_cut(source):
        raise Error("not a part of a video")
    if not private_dir(clips_dir()):
        raise Error("can't write in " + clips_dir())
    var s = media_span(source)
    var path = clip_path(source)
    var stem = String(path[byte = : path.byte_length() - 4]) + "-" + String(libc.getpid()) + "-" + String(now_ns())
    var argv: List[String] = ["ffmpeg", "-nostdin", "-y", "-loglevel", "error"]
    if is_address(s.file):
        argv.extend(["-protocol_whitelist", "https,tls,tcp" if s.file.startswith("https://") else "http,https,tls,tcp", "-rw_timeout", "20000000"])  # (a stalled server ends the cut: 20 s)
    else:
        argv.extend(["-protocol_whitelist", "file"])
    # (a hair before the part's first picture: a time written to the microsecond may fall just after it)
    argv.extend(["-ss", String(max(s.start - 0.001, 0.0)), "-i", s.file, "-t", String(s.end - s.start), "-map", "0:v:0", "-c:v", "libx264", "-preset", "ultrafast", "-crf", "21",
                 "-g", KEY_EVERY, "-pix_fmt", "yuv420p", "-an", "-movflags", "+faststart", "-threads", "2", stem + ".part.mp4"])
    return ClipCut(path, stem + ".part.mp4", stem + ".log", Process.start(argv, stem + ".log"))

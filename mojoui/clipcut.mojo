# mojoui.clipcut: a part of a long video as a small file of its own (robotics round 2, L1). A LeRobot dataset packs many episodes
# into one video file, often as AV1 with few key frames: the part a person picks is cut once (ffmpeg; H.264, a key frame every 15
# frames, no sound), kept in this person's cache, and plays from 0 like any clip: it seeks fast and any player shows it.
#
#   if can_cut(source): …                            # source: "…/file-000.mp4#t=10.9,21.6" (mojoui.mediaspan), a path or an https address
#   kept_clip(source)                                # the clip cut before, or ""
#   var c = begin_cut(source)                        # ffmpeg starts; c.finish(ctl) waits for it (a cancelled job stops it) → the clip's path
#
# An address is read by HTTP range: only the part's own bytes (and the file's index) cross the network. Where it leads is looked up
# first (curl): a redirect stays on the same server, or goes from the Hub to its own storage (may_lead), and ffmpeg follows none itself.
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
from mojoui.process import Process, file_tail, output
from mojoui.rangefetch import curl_quoted
from mojoui.shared import environment
from mojoui.utf8 import head

comptime MOST_BYTES = 512 << 20
comptime CLIP_MOST = 256 << 20  # (about six minutes at 720p)
comptime STALE_S = 3600  # a cut's own files this old were left by a process that ended
comptime LONGEST_S = 1800.0  # a longer part isn't an episode: it plays where it lies
comptime HOPS = 4  # redirects followed at most (a dataset that was renamed: two)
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


def _clean(file: String) -> Bool:
    """No control character in a name, nor a space in an address."""
    var least = 33 if is_address(file) else 32
    for b in file.as_bytes():
        if Int(b) < least or Int(b) == 127:
            return False
    return True


def can_cut(source: String) -> Bool:
    """A part (with an end, no longer than LONGEST_S) of a file named from the root, or at an https address (plain http: a test's own
    server only). Never a name with a control character in it, nor an address with a space (a folder on disk may have one)."""
    var s = media_span(source)
    if not _clean(s.file):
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
    return clips_dir() + "/" + head(sha256_hex(id + "|" + String(s.start) + "|" + String(s.end)), 24) + ".mp4"


def kept_clip(source: String) -> String:
    """The part's clip when it has been cut before, else ""."""
    if not can_cut(source):
        return ""
    var p = clip_path(source)
    return p if file_exists(p) else String("")


def server_of(address: String) -> String:
    """"https://host[:port]" of an address, in lower case; "" when it isn't written plainly (a user's name in it, a character no host has)."""
    var at = address.find("://").or_else(-1)
    if not is_address(address):
        return ""
    var host = String(address[byte = at + 3 :])
    for end in ["/", "?", "#"]:
        var n = host.find(end).or_else(-1)
        if n >= 0:
            host = String(String(host)[byte=:n])
    if host == "" or host.startswith(".") or host.startswith(":"):
        return ""
    for b in host.lower().as_bytes():
        var c = Int(b)
        if not ((c >= 97 and c <= 122) or (c >= 48 and c <= 57) or c == 45 or c == 46 or c == 58):  # (a-z 0-9 - . :)
            return ""
    return String(address[byte = : at + 3]) + host.lower()


def may_lead(source: String, to: String) -> Bool:
    """Whether an address may send ffmpeg on to another: on the same server, or from the Hub to its own (huggingface.co, *.huggingface.co,
    and *.hf.co, where the files themselves are). Any other host, this machine's network included, is nobody's to send it to."""
    var was = server_of(source)
    var now = server_of(to)
    if was == "" or now == "":
        return False
    if now == was:
        return True
    if _is_test_hub(source):  # (a stand-in Hub on this machine sends to its other name)
        return now.startswith("http://localhost:") or now.startswith("http://127.0.0.1:")
    return was == "https://huggingface.co" and now.startswith("https://") and now.find(":", 8).or_else(-1) < 0 and (now.endswith(".huggingface.co") or now.endswith(".hf.co"))


def _led(address: String, log: String, ctl: JobCtl) raises -> String:
    """The address the file is really at: each redirect looked at before it's followed (curl asks for the headers only). A cancelled job
    stops it. Without curl: the address itself (and ffmpeg goes nowhere from it, when it's one that can be told so)."""
    var at = address
    for _ in range(HOPS):
        var secure = at.startswith("https://")
        var config = ("url = " + curl_quoted(at) + "\nhead\noutput = \"/dev/null\"\nproto = \"" + ("=https" if secure else "=http") + "\"\nconnect-timeout = 10\nmax-time = 20\n"
                      + "write-out = \"LEADS %{response_code} %{redirect_url}\\n\"\n")
        var known = _certificates() if secure else String("")
        if known != "":
            config += "cacert = " + curl_quoted(known) + "\n"
        _ = libc.unlink(log)
        var curl: Process
        try:
            curl = Process.start_fed(["curl", "-q", "-sS", "-g", "-K", "-"], config, log)
        except:
            return at
        try:
            while curl.running():
                ctl.check()
                _ = libc.poll(0, 0, 4)
        except e:
            _ = curl.stop(500)
            _ = libc.unlink(log)
            raise e^
        var said = file_tail(log)
        _ = libc.unlink(log)
        var line = String("")
        for l in said.splitlines():
            if String(l).startswith("LEADS "):
                line = String(l)
        var words = line.split(" ", 2)
        if len(words) < 3 or curl.exit_code() != 0:
            raise Error(_last_line(said.replace(line, "")) if line != "" else _last_line(said))
        var to = String(String(words[2]).strip())
        if String(words[1]) == "405" or String(words[1]) == "501":  # (a server that doesn't answer this question: ffmpeg asks for the file itself)
            return at
        if String(words[1]).startswith("4") or String(words[1]).startswith("5"):
            raise Error(server_of(at) + " answered " + String(words[1]))
        if to == "":
            return at
        if not may_lead(address, to) or not _clean(to):
            raise Error(server_of(at) + " sends it on to " + (server_of(to) if server_of(to) != "" else String("another address")) + ", which isn't its own")
        at = to
        if server_of(at) != server_of(address):  # (the Hub's storage: the end of the way)
            return at
    raise Error(server_of(address) + " sends it on and on")


def _stays() -> List[String]:
    """ffmpeg's words for following no redirect itself (an ffmpeg that has no such option follows one, to https only)."""
    return ["-max_redirects", "0"] if "-max_redirects" in output(["ffmpeg", "-hide_banner", "-h", "protocol=https"]) else List[String]()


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
    return String(t[byte = t.rfind("\n").or_else(-1) + 1 :]) if t != "" else String("it stopped without a word")


def _certificates() -> String:
    """The authorities this machine trusts, one file ("": ffmpeg's own way)."""
    for p in [environment("SSL_CERT_FILE"), String("/etc/ssl/certs/ca-certificates.crt"), String("/etc/pki/tls/certs/ca-bundle.crt"), String("/etc/ssl/cert.pem")]:
        if p != "" and file_exists(p):
            return p
    return ""


def _clean_stale():
    """A cut's picture file and log that a process left behind when it ended."""
    try:
        for name in listdir(clips_dir()):  # (raw: only deleted)
            var f = String(name)
            if (f.endswith(".part") or f.endswith(".log")) and age_s(clips_dir() + "/" + f) >= STALE_S:
                _ = libc.unlink(clips_dir() + "/" + f)
    except:
        pass


def begin_cut(source: String, ctl: JobCtl = JobCtl(), most: Int = CLIP_MOST) raises -> ClipCut:
    """Starts ffmpeg on the part (raises where there's no ffmpeg: play the part where it lies). An address is looked up first, which
    waits for its server: on a job's thread, with its `ctl`. `most`: the clip's bytes at most."""
    if not can_cut(source):
        raise Error("not a part of a video")
    if not private_dir(clips_dir()):
        raise Error("can't write in " + clips_dir())
    _clean_stale()
    var s = media_span(source)
    if not is_address(s.file) and not file_exists(s.file):  # (a pipe nobody writes to would hold ffmpeg)
        raise Error("No such file: " + s.file)
    var path = clip_path(source)
    var stem = String(path[byte = : path.byte_length() - 4]) + "-" + String(libc.getpid()) + "-" + String(now_ns())  # (ascii: our own .mp4)
    var argv: List[String] = ["ffmpeg", "-nostdin", "-y", "-loglevel", "error"]
    var file = s.file
    if is_address(s.file):
        file = _led(s.file, stem + ".log", ctl)
        argv.extend(_stays())
        # (where an ffmpeg follows a redirect all the same, it obeys the whitelist: https or nowhere)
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
    argv.extend(["-ss", String(max(s.start - 0.001, 0.0)), "-i", file, "-t", String(s.end - s.start), "-map", "0:v:0", "-c:v", "libx264", "-preset", "ultrafast", "-crf", "21",
                 "-g", KEY_EVERY, "-pix_fmt", "yuv420p", "-an", "-movflags", "+faststart", "-threads", "2", "-fs", String(most), "-f", "mp4", stem + ".part"])  # (not an .mp4 yet: another window's keep_under passes it by)
    return ClipCut(path, stem + ".part", stem + ".log", Process.start(argv, stem + ".log"), most)

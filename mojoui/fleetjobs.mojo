# mojoui.fleetjobs: opening a folder of bags off the UI thread (goal 68 M4): mojoui.fleet reads every bag and writes
# the fleet (runs, moments, stops, story.json) into <folder>/fleet; every camera topic becomes a video there
# (mojoui.bag.camera_video: JPEGs into an AVI, H.264 into an MP4, nothing re-encoded). Progress: a step a bag, then a
# step a camera.
#
#   var job = fleet_job("~/bags")            # Job[FleetOpened]; poll it each frame
#   var f = job.result(); f.out (the story's folder), f.cameras (run, topic, path, first_s), f.problems
#   bag_argument()                           # the bags a native window was started with (`app /data/bags`), or ""
#   not_read(runs_sheet)                     # what the runs say wasn't read: a topic, why, in which runs (never silent)

from omxcore import Job, JobBody, JobCtl
from mojoui.uijobs import start_ui_job
from mojoui.fleet import read_fleet
from mojoui.bag import Bag, camera_video
from mojoui.clock import now_ns
from mojoui.files import file_stem, file_exists, file_name
from mojoui.shared import arguments
from mojoui.sheet import Sheet
from std.os import makedirs
from std.os.path import isdir


@fieldwise_init
struct FleetCamera(Copyable, Movable):
    var run: String
    var topic: String
    var path: String  # the video
    var first_s: Float64  # its first picture's time on the bag's clock (seconds): a time link's offset


struct FleetOpened(Movable):
    var out: String
    var runs: Int
    var hero: String
    var cameras: List[FleetCamera]
    var problems: List[String]
    var ms: Float64

    def __init__(out self, out_dir: String):
        self.out = out_dir
        self.runs = 0
        self.hero = ""
        self.cameras = List[FleetCamera]()
        self.problems = List[String]()
        self.ms = 0.0


def is_bag_file(path: String) -> Bool:
    return path.endswith(".mcap") or path.endswith(".db3")


def is_bag_path(path: String) -> Bool:
    """What Open bags takes: a folder (of bags, or a bag's own), an .mcap or a .db3."""
    return isdir(path) or (is_bag_file(path) and file_exists(path))


def bag_argument_in(words: List[String]) -> String:
    """The first of `words` after the program's own name that is a folder, an .mcap or a .db3 there is, or "". Never on a
    Python host (web.py, agent.py: their words are their own folders, a server's among them; OMX_OPEN names bags there)."""
    for w in words:
        if w.endswith(".py") or file_name(w).startswith("python"):
            return ""
    for i in range(1, len(words)):
        if not words[i].startswith("-") and is_bag_path(words[i]):
            return words[i]
    return ""


def bag_argument() -> String:
    """The bags the window was started with (`app /data/bags`), or "" (see bag_argument_in)."""
    return bag_argument_in(arguments())


def fleet_out(path: String) -> String:
    """Where the fleet of `path` is written: in the folder's own `fleet`; for one file, in the `fleet` beside it."""
    if isdir(path):
        return String(path.rstrip("/")) + "/fleet"
    return (String(path[byte = : path.rfind("/")]) if path.find("/") >= 0 else String(".")) + "/fleet/" + file_stem(path)


@fieldwise_init
struct NotRead(Copyable, Movable):
    """A topic nothing decoded, why, and the runs it is in."""

    var topic: String
    var reason: String
    var runs: List[String]


def not_read(runs: Sheet) -> List[NotRead]:
    """What a fleet's runs say wasn't read (their `skipped`: "topic (reason); …"), each topic and reason once."""
    var out = List[NotRead]()
    var c = runs.index("skipped")
    var name = runs.index("run")
    if c < 0 or name < 0:
        return out^
    for r in range(runs.rows()):
        if not runs.alive(r):
            continue
        for part in runs.plain_text(c, r).split("); /"):  # (a reason may hold "; " or parentheses; the next topic starts with a slash)
            var p = String(part)
            var cut = p.find(" (")
            if cut <= 0:
                continue
            var topic = String(p[byte=:cut])
            if not topic.startswith("/"):
                topic = "/" + topic
            var reason = String(p[byte = cut + 2 :])
            if reason.count("(") < reason.count(")"):  # (the last one's own closing parenthesis)
                var bare = String(reason[byte = : reason.byte_length() - 1])
                reason = bare
            var at = -1
            for k in range(len(out)):
                if out[k].topic == topic and out[k].reason == reason:
                    at = k
            if at < 0:
                out.append(NotRead(topic, reason, List[String]()))
                at = len(out) - 1
            out[at].runs.append(runs.plain_text(name, r))
    return out^


def not_read_words(topics: List[NotRead], files: Int) -> String:
    """"2 topics and 1 file not read" ("" when everything was)."""
    var names = List[String]()
    for t in topics:
        if not (t.topic in names):
            names.append(t.topic)
    var n = len(names)
    var out = (String(n) + (" topic" if n == 1 else " topics")) if n > 0 else String("")
    if files > 0:
        out += (" and " if n > 0 else "") + String(files) + (" file" if files == 1 else " files")
    return out + " not read" if out != "" else out


def camera_file(run: String, topic: String) -> String:
    """A camera's video file name: run__topic (slashes as _)."""
    return run + "__" + String(topic.lstrip("/")).replace("/", "_")


struct FleetJob(JobBody):
    comptime Out = FleetOpened
    var folder: String

    def __init__(out self, var folder: String):
        self.folder = folder^

    def run(mut self, ctl: JobCtl) raises -> FleetOpened:
        var t0 = now_ns()
        var f = read_fleet(self.folder, ctl)
        var out = FleetOpened(fleet_out(f.folder))
        out.runs = len(f.runs)
        out.hero = f.hero()
        out.problems = f.problems.copy()
        var vids = out.out + "/videos"
        makedirs(vids, exist_ok=True)
        var n = 0
        for r in f.runs:
            n += len(r.cameras)
        ctl.add_total(n)
        for r in f.runs:
            if len(r.cameras) == 0:
                continue
            var bag = Bag.open(r.path)
            for topic in r.cameras:
                ctl.check()
                try:
                    var k = bag.find(topic)
                    if bag.topics[k].count > 0:  # (camera_video names it .avi (JPEGs) or .mp4 (H.264) by what it holds)
                        var v = camera_video(bag, k, vids + "/" + camera_file(r.name, topic) + ".avi")
                        out.cameras.append(FleetCamera(r.name, topic, v.path, Float64(v.times_ns[0]) / 1e9))
                except e:
                    out.problems.append(r.name + " " + topic + ": " + String(e))
                ctl.advance(1)
        var videos = List[String]()
        var firsts = List[Float64]()
        for c in out.cameras:
            if c.run == out.hero:
                videos.append("videos/" + String(c.path[byte = c.path.rfind("/") + 1 :]))
                firsts.append(c.first_s)
        f.write(out.out, videos, firsts)
        out.ms = Float64(now_ns() - t0) / 1e6
        return out^


def fleet_job(folder: String) -> Job[FleetOpened]:
    return start_ui_job(FleetJob(folder))

# mojoui.fleetjobs: opening a folder of bags off the UI thread (goal 68 M4): mojoui.fleet reads every bag and writes
# the fleet (runs, moments, stops, story.json) into <folder>/fleet; every camera topic becomes a video there
# (mojoui.bag.camera_video: JPEGs into an AVI, H.264 into an MP4, nothing re-encoded). Progress: a step a bag, then a
# step a camera.
#
#   var job = fleet_job("~/bags")            # Job[FleetOpened]; poll it each frame
#   var f = job.result(); f.out (the story's folder), f.cameras (run, topic, path, first_s), f.problems
#   bag_argument()                           # the bags a native window was started with (`app /data/bags`), or ""
#   not_read(runs_sheet)                     # what the runs say wasn't read: a topic, why, in which runs (never silent)
#
# A LeRobot dataset's folder (mojoui.lerobotfleet) opens by the same job, as its episodes: f.dataset, f.unread (its features that
# aren't in the table). Nothing goes in its folder: f.out is in the cache. A picked episode is a job of its own:
#
# A link to a dataset on the Hugging Face Hub (hf://owner/name, or its address: mojoui.lerobothub) opens by the same job: what the table
# needs is fetched first (f.fetched says how much), and a picked episode's part and gripper come from there too.
#
#   var w = watch_job(part, data_file, 812)  # Job[EpisodeWatched]: the part of the video cut into a clip (mojoui.clipcut), and the
#                                            # gripper over the episode; poll it, or cancel it when another row is picked

from omxcore import Job, JobBody, JobCtl
from mojoui.charts import fixed
from mojoui.clipcut import begin_cut, is_address, kept_clip
from mojoui.lerobotfleet import episode_series, is_lerobot, lerobot_out, read_lerobot
from mojoui.hfdataset import is_hub_link
from mojoui.lerobothub import fetch_gripper, fetch_lerobot
from mojoui.rangefetch import megabytes
from mojoui.timeseries import TimeSeries
from mojoui.uijobs import start_ui_job
from mojoui.fleet import read_fleet
from mojoui.bag import Bag, camera_video, is_bag_file
from mojoui.clock import now_ns
from mojoui.files import python_host, file_stem, file_exists, local_path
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
    var dataset: String  # a LeRobot dataset's folder ("": bags)
    var unread: List[NotRead]  # what of the dataset isn't in the table (bags say it in their runs: not_read)
    var fetched: String  # what came from the Hub ("": the dataset lies here): "9.1 MB from Hugging Face in 1.9 s"
    var ms: Float64

    def __init__(out self, out_dir: String):
        self.out = out_dir
        self.fetched = ""
        self.dataset = ""
        self.unread = List[NotRead]()
        self.runs = 0
        self.hero = ""
        self.cameras = List[FleetCamera]()
        self.problems = List[String]()
        self.ms = 0.0


def is_bag_path(path: String) -> Bool:
    """What Open bags takes: a folder (of bags, a bag's own, or a LeRobot dataset), an .mcap or a .db3."""
    return isdir(path) or (is_bag_file(path) and file_exists(path))


def bag_argument_in(words: List[String]) -> String:
    """The first of `words` after the program's own name that is a folder, an .mcap or a .db3 there is, or a link to a dataset, or "". Never on a
    Python host (web.py, agent.py: their words are their own folders, a server's among them; OMX_OPEN names bags there)."""
    if python_host(words):
        return ""
    for i in range(1, len(words)):
        var path = local_path(words[i])
        if not path.startswith("-") and (is_hub_link(path) or is_bag_path(path)):
            return path
    return ""


def bag_argument() -> String:
    """The bags the window was started with (`app /data/bags`), or "" (see bag_argument_in)."""
    return bag_argument_in(arguments())


def fleet_out(path: String) -> String:
    """Where the fleet of `path` is written: in the folder's own `fleet`; for one file, in the `fleet` beside it."""
    if isdir(path):
        return String(path.rstrip("/")) + "/fleet"
    return (String(path[byte = : path.rfind("/").or_else(-1)]) if path.find("/").or_else(-1) >= 0 else String(".")) + "/fleet/" + file_stem(path)


@fieldwise_init
struct NotRead(Copyable, Movable):
    """A topic nothing decoded, why, and the runs it is in (a dataset's feature: no runs)."""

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
            var cut = p.find(" (").or_else(-1)
            if cut <= 0:
                continue
            var topic = String(p[byte=:cut])
            if not topic.startswith("/"):
                var topic_new = "/" + topic
                topic = topic_new^
            var reason = String(p[byte = cut + 2 :])
            if reason.endswith(")") and reason.count("(") < reason.count(")"):  # (the last one's own closing parenthesis)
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


def not_read_words(topics: List[NotRead], files: Int, thing: String = "topic") -> String:
    """"2 topics and 1 file not read" ("" when everything was); `thing`: what one is called ("feature")."""
    var names = List[String]()
    for t in topics:
        if not (t.topic in names):
            names.append(t.topic)
    var n = len(names)
    var out = (String(n) + " " + thing + ("" if n == 1 else "s")) if n > 0 else String("")
    if files > 0:
        out += (" and " if n > 0 else "") + String(files) + (" file" if files == 1 else " files")
    return out + " not read" if out != "" else out


def camera_file(run: String, topic: String) -> String:
    """A camera's video file name: run__topic (slashes as _)."""
    return run + "__" + String(topic.lstrip("/")).replace("/", "_")


def _dataset(folder: String, t0: Int, ctl: JobCtl) raises -> FleetOpened:
    """A LeRobot dataset's episodes and its story, in the cache."""
    var f = read_lerobot(folder, ctl)
    var out = FleetOpened(lerobot_out(f.folder))
    f.write(out.out)
    out.runs = f.episodes.rows()
    out.dataset = f.folder
    for s in f.skipped:
        out.unread.append(NotRead(s.name, s.type + ": " + s.reason, List[String]()))
    out.ms = Float64(now_ns() - t0) / 1e6
    return out^


struct FleetJob(JobBody):
    comptime Out = FleetOpened
    var folder: String

    def __init__(out self, var folder: String):
        self.folder = folder^

    def run(mut self, ctl: JobCtl) raises -> FleetOpened:
        var t0 = now_ns()
        if is_hub_link(self.folder):
            var got = fetch_lerobot(self.folder, ctl)
            var out = _dataset(got.folder, t0, ctl)
            out.fetched = megabytes(got.bytes) + " from Hugging Face in " + fixed(got.ms / 1000.0, 1) + " s (" + String(got.requests) + " requests)"
            return out^
        if is_lerobot(self.folder):
            return _dataset(self.folder, t0, ctl)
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
                videos.append("videos/" + String(c.path[byte = c.path.rfind("/").or_else(-1) + 1 :]))
                firsts.append(c.first_s)
        f.write(out.out, videos, firsts)
        out.ms = Float64(now_ns() - t0) / 1e6
        return out^


def fleet_job(folder: String) -> Job[FleetOpened]:
    return start_ui_job(FleetJob(folder))


# ---------------------------------------------------------------------------------------------- an episode picked: its clip, its gripper


struct EpisodeWatched(Movable):
    var part: String  # the part of the video asked for ("": none)
    var clip: String  # what plays: the part cut into a clip, or the part where it lies when it couldn't be cut
    var problem: String  # why it couldn't ("": it was)
    var episode: Int
    var series: TimeSeries  # the gripper, on the clip's own time (no names: none asked for, or the dataset has none)
    var series_problem: String
    var clip_ms: Float64
    var series_ms: Float64

    def __init__(out self, part: String, episode: Int):
        self.part = part
        self.clip = ""
        self.problem = ""
        self.episode = episode
        self.series = TimeSeries(List[Float64]())
        self.series_problem = ""
        self.clip_ms = 0.0
        self.series_ms = 0.0


struct WatchJob(JobBody):
    comptime Out = EpisodeWatched
    var part: String
    var data_file: String
    var episode: Int

    def __init__(out self, part: String, data_file: String, episode: Int):
        self.part = part
        self.data_file = data_file
        self.episode = episode

    def run(mut self, ctl: JobCtl) raises -> EpisodeWatched:
        """The cut runs in ffmpeg while this thread reads the frames."""
        var out = EpisodeWatched(self.part, self.episode)
        var t0 = now_ns()
        out.clip = kept_clip(self.part) if self.part != "" else String("")
        if self.part != "" and out.clip == "":
            try:
                var cut = begin_cut(self.part, ctl)
                self._frames(out, ctl)
                out.clip = cut.finish(ctl)
            except e:
                ctl.check()  # (cancelled: nothing to show)
                out.clip = self.part if not is_address(self.part) else String("")  # (a player opens files, not addresses)
                out.problem = String(e)
        if len(out.series.names) == 0 and out.series_problem == "":
            self._frames(out, ctl)
        out.clip_ms = Float64(now_ns() - t0) / 1e6
        ctl.check()
        return out^

    def _frames(self, mut out: EpisodeWatched, ctl: JobCtl):
        if self.data_file == "" or out.series_ms > 0.0:
            return
        var t0 = now_ns()
        try:
            fetch_gripper(self.data_file, ctl)
            out.series = episode_series(self.data_file, self.episode)
        except e:
            out.series_problem = String(e)
        out.series_ms = Float64(now_ns() - t0) / 1e6


def watch_job(part: String, data_file: String, episode: Int) -> Job[EpisodeWatched]:
    """`part`: the episode's video ("file.mp4#t=a,b"; "": no clip); `data_file`: the frames' file ("": no gripper)."""
    return start_ui_job(WatchJob(part, data_file, episode))

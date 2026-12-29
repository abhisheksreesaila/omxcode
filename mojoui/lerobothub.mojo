# mojoui.lerobothub: a LeRobot dataset opened from a link to it on the Hugging Face Hub (robotics round 2, L2): what its episodes table
# needs is fetched into a folder of its own (mojoui.hfdataset), and mojoui.lerobotfleet reads that folder as any other. DROID 1.0.1's
# 95,658 episodes: 9 MB of its 1.8 TB.
#
#   var got = fetch_lerobot("hf://lerobot/droid_1.0.1", ctl)   # got.folder; got.bytes, got.requests (0 when it was all here)
#   var f = read_lerobot(got.folder)
#   fetch_gripper(data_file, ctl)                              # an episode picked: its data file's gripper and time columns (0.5 MB of 104)
#   clip_source(cell)                                          # the episode's video, where it can be cut from: a file here, or its address on the Hub

from omxcore import JobCtl, parquet_columns
from mojoui.clock import now_ns
from mojoui.clipcut import LONGEST_S
from mojoui.files import file_exists
from mojoui.hfdataset import HubDataset, dataset_link, hub_file
from mojoui.json import Json
from mojoui.lerobotfleet import _features, _in_dataset, _v3_names, dataset_of, gripper_features
from mojoui.mediaspan import media_span, with_span

comptime INFO = "meta/info.json"
comptime TASKS = "meta/tasks.parquet"
comptime MOST_INFO = 4 << 20


@fieldwise_init
struct Fetched(Copyable, Movable):
    var folder: String
    var repo: String
    var bytes: Int  # from the Hub, now
    var requests: Int
    var ms: Float64


def episode_columns(info: Json, have: List[String]) -> List[String]:
    """Of a meta/episodes file's columns (`have`; DROID's have 331), those read_lerobot may read: all but the statistics, and of those
    the success flags', the gripper's and the task's. (LeRobot's own bookkeeping aside: where its rows of metadata and frames are.)"""
    var told = List[String]()
    for f in _features(info):
        if f.values == 1 and ("success" in f.name.lower() or "gripper_position" in f.name.lower()):
            for part in ["min", "max", "mean"]:
                told.append("stats/" + f.name + "/" + part)
    told.append("stats/task_index/min")
    var out = List[String]()
    for name in have:
        if name in told if name.startswith("stats/") else not (name.startswith("meta/") or name == "dataset_from_index" or name == "dataset_to_index"):
            out.append(name)
    return out^


def check_paths(info: Json) raises:
    """Raises when info.json's templates would name anything but files of the dataset (`..`, a path from the root, an address)."""
    var v2 = info.text(info.get(0, "codebase_version")).startswith("v2")
    for key in ["data_path", "video_path"]:
        var template = info.text(info.get(0, key))
        if template == "":
            continue
        var bad = "://" in template
        if v2:
            template = _v3_names(template)
        var names: List[String] = ["camera"]  # (a dataset without a camera, or a feature, says where its files are all the same)
        for f in _features(info):
            if f.dtype == "video":
                names.append(f.name)
        for name in names:
            if bad:
                break
            try:
                var made = _in_dataset(template, name, 0, 0)  # (a number a million digits wide is refused before it's written)
                bad = "/" not in made or made.startswith("/") or made.startswith("meta/") or made.byte_length() > 1000
            except:
                bad = True
        if bad:
            raise Error("this dataset isn't opened: its meta/info.json says its files are at \"" + String(template[byte = : min(template.byte_length(), 120)]) + "\", which isn't a path inside it")


def fetch_lerobot(link: String, ctl: JobCtl = JobCtl()) raises -> Fetched:
    """What the episodes table of the dataset at `link` needs, in a folder read_lerobot opens."""
    var t0 = now_ns()
    var d = HubDataset(dataset_link(link), "meta", ctl)
    if INFO not in d.listed:
        raise Error("Hugging Face: " + d.repo + " isn't a LeRobot dataset (it has no " + INFO + ")")
    var tables = List[String]()  # v3
    var lines = List[String]()  # v2
    for f in d.listed:
        if f.startswith("meta/episodes/") and f.endswith(".parquet"):
            tables.append(f)
        elif f == "meta/episodes.jsonl" or f == "meta/episodes_stats.jsonl":
            lines.append(f)
    if len(tables) == 0 and len(lines) == 0:
        raise Error("Hugging Face: " + d.repo + " has no meta/episodes: nothing says which episodes it holds (LeRobot v2 and v3 open here)")
    d.want(INFO, MOST_INFO)
    if len(tables) > 0:
        if TASKS in d.listed:
            d.want(TASKS)
        d.footers(tables, ctl)  # (and the two above, in the same go)
    else:
        for f in lines:
            d.want(f, 1 << 30)
        d.fetch(ctl)
    var info = Json.parse(open(d.folder + "/" + INFO, "r").read())
    check_paths(info)
    for f in tables:
        d.want_columns(f, episode_columns(info, parquet_columns(d.folder + "/" + f)), ctl)
    d.fetch(ctl)
    return Fetched(d.folder, d.repo, d.store.bytes, d.store.requests, Float64(now_ns() - t0) / 1e6)


def fetch_gripper(data_file: String, ctl: JobCtl = JobCtl()) raises:
    """The columns episode_series reads of a data file, when the dataset is one kept from the Hub (else nothing)."""
    var at = hub_file(data_file)
    if not at:
        return
    var info = Json.parse(open(dataset_of(data_file) + "/" + INFO, "r").read())
    var want = gripper_features(_features(info))
    if len(want) == 0:
        return
    want.extend(["episode_index", "timestamp"])
    var d = HubDataset(at.value())
    ref name = at.value().name
    d.find(name, ctl)
    d.footers([name], ctl)
    d.want_columns(name, want, ctl)
    d.fetch(ctl)


def clip_source(cell: String) -> String:
    """A camera cell's video as mojoui.clipcut takes it: itself when the file is here; from the Hub, the same part at the file's address
    there (a v2 episode's file, whole: its first half hour); "" when it is nowhere."""
    var s = media_span(cell)
    if file_exists(s.file):
        return cell
    var at = hub_file(s.file)
    if not at or at.value().name == "":
        return ""
    return with_span(at.value().address(), s.start, s.end if s.end > 0 else s.start + LONGEST_S)

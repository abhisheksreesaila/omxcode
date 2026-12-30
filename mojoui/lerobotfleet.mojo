# mojoui.lerobotfleet: a LeRobot dataset (v3, v2) as a fleet, its episodes first (robotics round 2, L1). One row per episode, read
# from meta/episodes/*.parquet and nothing else, and of those files only the columns named here (DROID's have 331): 95,658
# episodes open in about a second, with no frame and no video read. A v2 dataset's come from meta/episodes.jsonl (and
# episodes_stats.jsonl, where it has a gripper or a success flag); its videos are a file an episode.
#
#   if is_lerobot(folder): …                    # meta/info.json says codebase_version
#   var f = read_lerobot(folder, ctl)           # ctl: a JobCtl (progress: one step a file); raises for another version, saying so
#   f.episodes                                  # the table, below
#   f.write(lerobot_out(folder))                # episodes.parquet, skipped.csv, story.json: in the cache, never in the dataset
#   episode_series(data_file, 812)              # one episode's gripper over time (a TimeSeries): the first thing that reads data/
#
# episodes: episode, task (the episode's `tasks`; else its flat `task`; else tasks.parquet by its lowest task_index), success
#   (when a one-value feature of info.json is called …success…: true when any frame of the episode says so), length (frames),
#   seconds (length / fps), gripper_min, gripper_max, gripper_range (the first one-value feature called …gripper_position…,
#   what the robot did (observation…) before what it was told (action…)), then every plain column the dataset's own episodes files add
#   (uuid, building, …), one column a camera (the episode's part of its video file, "…/file-000.mp4#t=10.9,21.6":
#   mojoui.mediaspan, which any player of ours opens as a video of its own), and data_file (where its frames are).
# Every name comes from meta/info.json. What isn't in the table is said: `skipped` (a feature, why), as a fleet of bags says
# its topics (mojoui.fleet).
#
# A list column of one number (stats/…/min) reads as omxcore's VECTOR of 1. A list of booleans it doesn't read (a bool feature's min and
# max), so success goes by the mean, which is a number: over 0 when any frame is true.

from std.collections import Dict
from std.os import listdir
from std.memory import Pointer
from std.os.path import isdir
from omxcore import (Table, SharedTable, JobCtl, UNCOMPRESSED, read_parquet, parquet_columns, write_parquet, TEXT as MX_TEXT,
                     INT as MX_INT, BOOL as MX_BOOL, FLOAT as MX_FLOAT, VECTOR as MX_VECTOR)
from omxcore.fdio import fd_of
from omxcore.parquet import LV_TEXT, _Mapped, _VecState, _file_size, _finish_vector, _open_file, _plan_columns, _read_footer, _read_vector_chunk
from omxcore.robot.readers.lerobot import video_relpath
from omxcore.thrift import ThriftReader
from mojoui import libc
from mojoui.charts import grouped
from mojoui.clipcut import cache_home
from mojoui.files import file_name
from mojoui.hash import sha256_hex
from mojoui.hfdataset import hub_file
from mojoui.json import Json, json_string, J_ARRAY, J_BOOL
from mojoui.mediaspan import with_span, LAST_S
from mojoui.shared import make_dir
from mojoui.numformat import ColumnFormat, NUMBER
from mojoui.sheet import FLOAT, Sheet
from mojoui.sqlname import quote_ident
from mojoui.timeseries import TimeSeries

comptime EPISODES_FILE = "episodes.parquet"  # the story's sheet: its table is called `episodes`
comptime CLOCKS = ",timestamp,frame_index,episode_index,index,task_index,"  # what every LeRobot frame carries: not a loss
comptime TINY = 0.1  # a gripper that moved under this share of its range over the whole dataset "never closed"


@fieldwise_init
struct Feature(Copyable, Movable):
    """One of info.json's features: what each frame holds."""

    var name: String
    var dtype: String  # float32, bool, string, video, …
    var values: Int  # how many a frame holds


@fieldwise_init
struct SkippedFeature(Copyable, Movable):
    """Something the dataset holds that isn't in the episodes table, and why."""

    var name: String
    var type: String
    var reason: String


struct LeRobotFleet(Movable):
    var folder: String  # absolute
    var version: String  # v3.0
    var fps: Float64
    var robot: String
    var episodes: SharedTable
    var cameras: List[String]  # the table's camera columns, in info.json's order
    var success: String  # the feature success is read from ("": the dataset has none)
    var gripper: String  # the feature the gripper columns are read from ("": none, or its episodes' min and max aren't kept)
    var tiny: Float64  # a gripper range under this is hardly any: TINY of the whole dataset's range
    var skipped: List[SkippedFeature]

    def __init__(out self, folder: String):
        self.folder = folder
        self.version = ""
        self.fps = 0.0
        self.robot = ""
        self.episodes = Table.empty().share()
        self.cameras = List[String]()
        self.success = ""
        self.gripper = ""
        self.tiny = 0.0
        self.skipped = List[SkippedFeature]()

    def name(self) -> String:
        """The folder's name; for one kept from the Hugging Face Hub (mojoui.hfdataset), the dataset's own: owner/name."""
        var hub = hub_file(self.folder)
        return hub.value().repo if hub else file_name(self.folder)

    def write(self, dest: String) raises:
        """episodes.parquet, skipped.csv and story.json in dest (made if missing)."""
        make_dir(dest)
        write_parquet(dest + "/" + EPISODES_FILE, self.episodes, "", UNCOMPRESSED)
        var t = Table.empty()
        var a = t.add_column("feature", MX_TEXT)
        var b = t.add_column("type", MX_TEXT)
        var c = t.add_column("reason", MX_TEXT)
        for s in self.skipped:
            t.append_text(a, s.name)
            t.append_text(b, s.type)
            t.append_text(c, s.reason)
        Sheet(t^.share(), False).write_csv(dest + "/skipped.csv")
        with open(dest + "/story.json", "w") as f:
            f.write(self.story())

    def questions(self) -> List[Tuple[String, String, String]]:
        """The story's questions (name, words, SQL): those this dataset's columns can answer."""
        var q = List[Tuple[String, String, String]]()
        var clip = String("")  # (every camera: a picked cell plays its own)
        for c in self.cameras:
            clip += ", " + quote_ident(c)
        var won = String("success = TRUE AND ") if self.success != "" else String("")
        var who = String("successes") if self.success != "" else String("episodes")
        if self.gripper != "":
            q.append(("never_closed", "Which " + who + " were told to take or put something, but hardly moved the gripper?",
                      "SELECT episode, task, gripper_range, seconds" + clip + " FROM episodes WHERE " + won + "gripper_range < " + String(self.tiny)
                      + " AND " + says_any("task", grip_words()) + " ORDER BY gripper_range, episode"))
            q.append(("gripper_still", "Which " + who + " have a gripper reading that never changed at all?",
                      "SELECT episode, task, gripper_min, seconds" + clip + " FROM episodes WHERE " + won + "gripper_range = 0 ORDER BY episode"))
        if self.success != "":
            q.append(("success_by_task", "Which tasks fail the most?",
                      "SELECT task, COUNT(*) AS episodes, SUM(CASE WHEN success = TRUE THEN 0 ELSE 1 END) AS failures FROM episodes GROUP BY task ORDER BY failures DESC, episodes DESC LIMIT 100"))
        q.append(("shortest", "Which " + who + " are the shortest?",
                  "SELECT episode, task, length, seconds" + clip + " FROM episodes" + (" WHERE success = TRUE" if self.success != "" else "") + " ORDER BY length, episode LIMIT 100"))
        q.append(("no_instruction", "Which " + who + " don't say what the task was?",
                  "SELECT episode, seconds" + clip + " FROM episodes WHERE " + won + "(task IS NULL OR task = '') ORDER BY episode"))
        return q^

    def story(self) -> String:
        """The starter (mojoui.starter) that opens the episodes: the sheet, its questions, and the first camera's column playing in a card."""
        var hub = hub_file(self.folder)
        var read = String(" dataset, read where it lies: its list of episodes only. Nothing is written into its folder.")
        if hub:
            read = " dataset on Hugging Face, at commit " + String(hub.value().sha[byte=:7]) + ": its list of episodes was fetched, and nothing else. A picked episode's video comes when you pick it."
        var s = String("{\n  \"title\": ") + json_string(self.name() + ": " + grouped(self.episodes.rows()) + " robot episodes") + ",\n"
        s += "  \"start\": \"Open the episodes\",\n"
        s += "  \"lead\": " + json_string("Every episode of " + (self.name() if hub else self.folder) + (" (" + self.robot + ")" if self.robot != "" else "") + " as a row: its task" + (", how it ended" if self.success != "" else "") + (", how far the gripper moved" if self.gripper != "" else "") + ", how long it took. Pick a row to watch it.") + ",\n"
        s += "  \"credit\": " + json_string("A LeRobot " + self.version + read) + ",\n"
        s += "  \"license\": \"as the dataset's own (see its README)\",\n  \"source\": " + json_string(self.folder) + ",\n"
        s += "  \"sheet\": " + json_string(EPISODES_FILE) + ",\n  \"tables\": [],\n"
        s += "  \"links\": [" + (json_string("episodes." + self.cameras[0] + " = camera.file") if len(self.cameras) > 0 else String("")) + "],\n"
        s += "  \"questions\": [\n"
        var q = self.questions()
        for i in range(len(q)):
            s += "    {\"name\": " + json_string(q[i][0]) + ", \"question\": " + json_string(q[i][1]) + ", \"sql\": " + json_string(q[i][2]) + "}" + ("," if i < len(q) - 1 else "") + "\n"
        s += "  ]\n}\n"
        return s


def grip_words() -> List[String]:
    """What an instruction says when the gripper has to close (docs/research/droid-look-closer-2026-12.md)."""
    return ["put", "place", "take", "remove", "pick", "grab", "lift", "insert", "hang", "stack"]


def episode_formats(mut s: Sheet):
    """The numbers of an episodes table, or of an answer about it, as a person reads them (11.1 s, 0.0123): the values stay whole."""
    for c in range(s.columns()):
        var n = s.name(c)
        if s.kind(c) == FLOAT and (n == "seconds" or n == "gripper_min" or n == "gripper_max" or n == "gripper_range"):
            s.set_format(c, ColumnFormat(NUMBER, 1 if n == "seconds" else 4, True, False, "$"))


def says_any(column: String, words: List[String]) -> String:
    """SQL: the text holds one of `words`, whole and in any case ("Put it", "open it,put"; not "input" or "take-away"). The
    engine has no regular expressions: a comma, a full stop and the bar between an episode's tasks count as spaces."""
    var text = "lower(" + column + ")"
    for mark in [",", ".", "|"]:
        text = "replace(" + text + ", '" + mark + "', ' ')"
    text = "' ' || " + text + " || ' '"
    var out = String("(")
    for i in range(len(words)):
        out += (" OR " if i > 0 else "") + text + " LIKE '% " + words[i] + " %'"
    return out + ")"


# ---------------------------------------------------------------------------------------------------------------- the folder


comptime INFO_MOST = 16 << 20  # bytes of meta/info.json (a real one is a few KB)
comptime EPISODES_MOST = 512 << 20  # of a v2 dataset's episodes.jsonl (DROID's 95,658 take about 20 MB) …
comptime STATS_MOST = 1 << 30  # … and of its episodes_stats.jsonl
comptime NUMBER_MOST = 1 << 31  # a chunk's or a file's number is under this
comptime WIDTH_MOST = 12  # a path template writes a number at most this wide
comptime FPS_LEAST = 0.1  # frames a second a robot's recording has
comptime FPS_MOST = 10_000.0
comptime TEMPLATE_MOST = 512  # bytes of a path template, and of a camera's name


def _is_own(root: String, path: String) -> Bool:
    """A regular file of the dataset at `root` (a real path), links followed: one that leads out of it isn't, except to where the
    Hugging Face cache keeps the same dataset's files (<datasets--name>/snapshots/<commit> is all links into its own blobs)."""
    if libc.file_mode(path) & 0o170000 != 0o100000:
        return False
    var real = libc.realpath(path)
    if root == "" or real == "":  # (nothing there, or gone since: nobody's)
        return False
    if real.startswith(root + "/"):
        return True
    var cut = root.rfind("/snapshots/").or_else(-1)
    if cut < 0 or root.find("/", cut + 11).or_else(-1) >= 0:
        return False
    var repo = String(root[byte=:cut])
    return file_name(repo).startswith("datasets--") and real.startswith(repo + "/blobs/")


def _own_text(root: String, name: String, most: Int) raises -> String:
    """A text file of the dataset, whole; raises when it isn't its own (_is_own) or holds more than `most` bytes."""
    var path = root + "/" + name
    if not _is_own(root, path):
        raise Error(name + " isn't a file of this dataset")
    var fd = libc.open_read(path, waits=False)
    if fd < 0:
        raise Error("can't read " + path)
    var n = libc.file_size(fd)
    if n < 0 or n > most:
        _ = libc.close(fd)
        raise Error(name + " is larger than " + String(most >> 20) + " MB")
    _ = libc.lseek(fd, 0)
    var b = List[UInt8](length=n, fill=0)
    var done = 0
    while done < n:
        var got = libc.read_fd(fd, Int(b.unsafe_ptr()) + done, n - done)
        if got <= 0:
            break
        done += got
    _ = libc.close(fd)
    return String(from_utf8_lossy=Span(b)[:done])


def is_lerobot(folder: String) -> Bool:
    """A LeRobot dataset's folder: meta/info.json names a codebase_version (read_lerobot says which ones it reads)."""
    var root = libc.realpath(folder)
    if root == "" or not isdir(root):
        return False
    try:
        var j = Json.parse(_own_text(root, "meta/info.json", INFO_MOST))
        return j.text(j.get(0, "codebase_version")) != ""
    except:
        return False


def lerobot_out(folder: String) -> String:
    """Where a dataset's fleet is written: this person's cache (mojoui.clipcut.cache_home), under lerobot; one
    folder a dataset (its name and a mark of where it lies). Safe to delete: it's made again at each open."""
    var real = libc.realpath(folder)
    if real == "":
        real = folder
    return cache_home() + "/lerobot/" + file_name(real) + "-" + String(sha256_hex(real)[byte=:8])


def _parquets(root: String, dir: String, mut out: List[String], depth: Int = 0):
    """The dataset's own Parquet files under dir by name (chunk-000/file-000.parquet). A folder that is a link isn't followed, and
    `dir` itself is walked only where it lies in the dataset."""
    if root == "" or not libc.realpath(dir).startswith(root + "/"):
        return
    var names = List[String]()
    try:
        for n in listdir(dir):
            names.append(String(n))
    except:
        return
    sort(names)
    for n in names:
        var p = dir + "/" + n
        if n.endswith(".parquet") and _is_own(root, p):
            out.append(p)
        elif depth < 4 and isdir(p) and libc.realpath(p) == libc.realpath(dir) + "/" + n:
            _parquets(root, p, out, depth + 1)


def _features(j: Json) -> List[Feature]:
    var out = List[Feature]()
    var f = j.get(0, "features")
    for i in range(j.size(f) if f >= 0 else 0):
        var n = j.at(f, i)
        var shape = j.get(n, "shape")
        var values = 1
        for k in range(j.size(shape) if shape >= 0 else 0):
            values *= j.number(j.at(shape, k), 1)
        out.append(Feature(j.key(f, i), j.text(j.get(n, "dtype")), values))
    return out^


def gripper_features(features: List[Feature]) -> List[String]:
    """The one-value features that are a gripper's position, what the robot did before what it was told to do."""
    var out = List[String]()
    for told in [False, True]:
        for f in features:
            if "gripper_position" in f.name.lower() and f.values == 1 and f.dtype.startswith("float") and f.name.startswith("action") == told:
                out.append(f.name)
    return out^


def _read(path: String, columns: List[String]) raises -> Table:
    var r = read_parquet(path, columns)
    return r.take_table()


def _present(want: List[String], have: List[String]) -> List[String]:
    var out = List[String]()
    for w in want:
        if w in have:
            out.append(w)
    return out^


def _short(camera: String) -> String:
    """observation.images.wrist_left → wrist_left."""
    return String(camera[byte = camera.rfind(".").or_else(-1) + 1 :])


def _tasks_by_index(folder: String) -> Dict[Int, String]:
    """meta/tasks.parquet: task_index → its words (the text column's name differs between writers)."""
    var out = Dict[Int, String]()
    if not _is_own(folder, folder + "/meta/tasks.parquet"):
        return out^
    try:
        var t = _read(folder + "/meta/tasks.parquet", parquet_columns(folder + "/meta/tasks.parquet"))
        var c = -1
        for k in range(t.columns()):
            if t.kind(k) == MX_TEXT and c < 0:
                c = k
        var i = t.index("task_index")
        if c >= 0 and i >= 0:
            for r in range(t.rows()):
                if not t.is_null(i, r) and not t.is_null(c, r):
                    out[Int(t.get(i, r))] = t.text_of(c, Int(t.get(c, r)))
    except:
        pass
    return out^


struct _Part(Movable):
    """What one file of meta/episodes gives, each kind of column read by itself (one that can't be read says so and takes
    nothing else with it)."""

    var plain: Table  # episode_index, length, where its frames and clips are
    var stats: Table
    var tasks: List[Table]  # `tasks`, `task`, stats/task_index/min, one column each: an episode's words are the first's that has some
    var extra: Table  # the dataset's own columns

    def __init__(out self):
        self.plain = Table.empty()
        self.stats = Table.empty()
        self.tasks = List[Table]()
        self.extra = Table.empty()


def _some_words(path: String, name: String) raises -> Table:
    """A column of lists of one string a row as TEXT, a row whose list is empty, or holds a NULL, as NULL. omxcore's own read_parquet
    refuses the whole column for one such row; its page reader takes any row that comes to less than a string for a NULL one when the
    level that tells them apart is above every level there is. (A raise on the way lets go of the file too: _Mapped's destructor.)"""
    var file = _open_file(path)
    var n = _file_size(file, path)
    if n < 12:
        raise Error(path + " isn't a Parquet file")
    var map = _Mapped(fd_of(file), 0, n, path)
    var tail = Pointer[UInt8, MutUntrackedOrigin](unsafe_from_address=map.data + n - 8)
    var length = 0
    for i in range(4):
        length |= Int(tail.unsafe_offset(i)[]) << (8 * i)
    if length <= 0 or length > n - 12:
        raise Error(path + " isn't a Parquet file")
    var r = ThriftReader(map.data + n - 8 - length, length)
    var footer = _read_footer(r)
    var plan = _plan_columns(path, footer.leaves, List[String](), List[Int](), [name], True)
    if len(plan.nested) != 1 or plan.nested[0].vtype != LV_TEXT:
        raise Error(name + " isn't a list of strings")
    var column = plan.nested[0].copy()
    column.def_at_rep = column.max_def + 1
    var state = _VecState()
    var t = Table.empty()
    _ = t.add_column(name, MX_TEXT)
    for g in range(len(footer.groups)):
        if column.chunk >= len(footer.groups[g]):
            raise Error(path + " is damaged")
        _ = _read_vector_chunk(map.data, n, footer.groups[g][column.chunk], column, t.cols[0], state)
    _finish_vector(t.cols[0], column, state)
    map.release()
    _ = file^
    t.check()
    return t^


def _read_tasks(path: String, have: List[String], rows: Int) -> List[Table]:
    """Where the file's episodes say their task: `tasks`, then (while a row still has none) the flat `task`, then the lowest
    task_index. A column that can't be read (several tasks an episode) is left out."""
    var out = List[Table]()
    for name in ["tasks", "task", "stats/task_index/min"]:
        if not (name in have):
            continue
        try:
            var t: Table
            try:
                t = _read(path, [name])
            except e:
                if name != "tasks":
                    raise e^
                t = _some_words(path, name)
            if t.rows() != rows:
                continue
            var all = True
            for r in range(rows):
                if t.is_null(0, r):
                    all = False
                    break
            out.append(t^)
            if all:
                break
        except:
            pass
    return out^


def _real(t: Table, c: Int, r: Int) -> Float64:
    """A number, whether a plain column's or a list's of one; NaN when there's none."""
    if c < 0 or t.is_null(c, r):
        return Float64(0) / Float64(0)
    if t.kind(c) == MX_VECTOR:
        return Float64(t.vector(c, r)[0])
    return t.get_float(c, r) if t.kind(c) == MX_FLOAT else Float64(Int(t.get(c, r)))


def _finite(v: Float64) -> Bool:
    return v - v == 0.0


def _put_real(mut t: Table, c: Int, v: Float64) raises:
    """v, or NULL when it's no number (NaN, or a statistic written as infinity)."""
    if not _finite(v):
        t.append_null(c)
    else:
        t.append_float(c, v)


struct _Camera(Copyable, Movable):
    var key: String  # observation.images.wrist_left
    var column: Int
    var files: Dict[Int, String]  # chunk << 32 | file → its path

    def __init__(out self, key: String, column: Int):
        self.key = key
        self.column = column
        self.files = Dict[Int, String]()


def _in_dataset(template: String, key: String, chunk: Int, file: Int) raises -> String:
    """omxcore's video_relpath (a template filled in; raises when it leaves the dataset), for a template from somebody else's
    info.json: a number a million digits wide is refused before it is written."""
    if template.byte_length() > TEMPLATE_MOST or key.byte_length() > TEMPLATE_MOST:
        raise Error("a path in info.json is too long")
    var parts = template.split("{")
    for i in range(1, len(parts)):
        var field = String(parts[i])
        var end = field.find("}").or_else(-1)
        var colon = field.find(":").or_else(-1)
        if end < 0 or colon < 0 or colon > end:
            continue  # (no width: video_relpath says what else is wrong)
        var width = String(field[byte = colon + 1 : end]).removesuffix("d")
        var ok = 1 <= width.byte_length() <= 3
        for b in width.as_bytes():
            ok = ok and 48 <= Int(b) <= 57
        if not ok or Int(width) > WIDTH_MOST:
            raise Error("a path in info.json writes a number more than " + String(WIDTH_MOST) + " digits wide")
    return video_relpath(template, key, chunk, file)


def _number(t: Table, c: Int, r: Int) -> Int:
    """A chunk's or a file's number; -1 when there's none, or it can't be one."""
    if c < 0 or t.is_null(c, r):
        return -1
    var v = Int(t.get(c, r))
    return v if 0 <= v < NUMBER_MOST else -1


def _placed(folder: String, template: String, key: String, chunk: Int, file: Int, mut kept: Dict[Int, String]) raises -> String:
    """A file of the dataset by its numbers (kept: a few files hold thousands of episodes). Raises for a template that
    leaves the folder, and for a number no file has (which could be taken for another's)."""
    if not (0 <= chunk < NUMBER_MOST and 0 <= file < NUMBER_MOST):
        raise Error("no file has the number " + String(chunk) + " / " + String(file))
    var at = (chunk << 32) | file
    var found = kept.get(at)
    if found:
        return found.value()
    var p = folder + "/" + _in_dataset(template, key, chunk, file)
    kept[at] = p
    return p


def _v3_names(template: String) -> String:
    """A v2 path template in v3's words: the file's number is the episode's."""
    return template.replace("{episode_chunk", "{chunk_index").replace("{episode_index", "{file_index")


def _v2_columns(root: String, features: List[Feature]) -> List[String]:
    """What a v2 dataset has of the columns v3 keeps in meta/episodes: a video a camera and an episode, and the statistics of each
    feature when it writes them per episode (v2.1's episodes_stats.jsonl)."""
    var out: List[String] = ["episode_index", "length", "tasks"]
    var stats = _is_own(root, root + "/meta/episodes_stats.jsonl")
    for f in features:
        if f.dtype == "video":
            out.append("videos/" + f.name + "/from_timestamp")
        elif stats:
            for part in ["min", "max", "mean"]:
                out.append("stats/" + f.name + "/" + part)
    return out^


def _first_number(j: Json, stats: Int, feature: String, part: String) -> Float64:
    """stats[feature][part], or the first of its list; a boolean as 0 or 1; NaN when it isn't there or isn't a number."""
    var v = j.get(j.get(stats, feature), part) if stats >= 0 and feature != "" and j.get(stats, feature) >= 0 else -1
    while j.kind(v) == J_ARRAY:
        v = j.at(v, 0)
    if j.kind(v) == J_BOOL:
        return 1.0 if j.flag(v) else 0.0
    return j.real(v, Float64(0) / Float64(0))


def _v2_part(root: String, chunk: Int, success: String, gripper: String, mut skipped: List[SkippedFeature], ctl: JobCtl) raises -> _Part:
    """meta/episodes.jsonl (a line an episode), and of episodes_stats.jsonl only what the table shows, as one of v3's files."""
    var p = _Part()
    var e = p.plain.add_column("episode_index", MX_INT)
    var n = p.plain.add_column("length", MX_INT)
    var dc = p.plain.add_column("data/chunk_index", MX_INT)
    var df = p.plain.add_column("data/file_index", MX_INT)
    var words = Table.empty()
    var task = words.add_column("tasks", MX_TEXT)
    var row_of = Dict[Int, Int]()
    var text = _own_text(root, "meta/episodes.jsonl", EPISODES_MOST)
    for line in text.splitlines():
        if String(line).strip() == "":
            continue
        ctl.check()
        var j = Json.parse(String(line))
        var ep = j.number(j.get(0, "episode_index"), -1)
        if ep < 0:
            raise Error(root + "/meta/episodes.jsonl: a line has no episode_index")
        if len(row_of) == 0:  # (what this dataset adds of its own)
            for i in range(j.size(0)):
                var key = j.key(0, i)
                if key != "episode_index" and key != "tasks" and key != "length":
                    skipped.append(SkippedFeature(key, "meta/episodes.jsonl", "the dataset's own field: read from v3 datasets only"))
        row_of[ep] = p.plain.rows()
        p.plain.append(e, Int64(ep))
        p.plain.append(n, Int64(j.number(j.get(0, "length"), 0)))
        p.plain.append(dc, Int64(ep // max(chunk, 1)))
        p.plain.append(df, Int64(ep))
        var tasks = j.get(0, "tasks")
        var said = String("")
        for i in range(j.size(tasks) if tasks >= 0 else 0):
            said += ("|" if i > 0 else "") + j.text(j.at(tasks, i))
        words.append_text(task, said)
    p.plain.check()
    words.check()
    p.tasks.append(words^)
    if success == "" and gripper == "":
        return p^
    var nan = Float64(0) / Float64(0)
    var won = List[Float64](length=p.plain.rows(), fill=nan)
    var low = List[Float64](length=p.plain.rows(), fill=nan)
    var high = List[Float64](length=p.plain.rows(), fill=nan)
    try:
        text = _own_text(root, "meta/episodes_stats.jsonl", STATS_MOST)
    except e:
        text = ""
        skipped.append(SkippedFeature("episodes_stats.jsonl", "meta/episodes_stats.jsonl", String(e) + ": success and the gripper's columns are empty"))
    for line in text.splitlines():
        if String(line).strip() == "":
            continue
        ctl.check()
        var j = Json.parse(String(line))
        var at = row_of.get(j.number(j.get(0, "episode_index"), -1))
        if at:
            var s = j.get(0, "stats")
            won[at.value()] = _first_number(j, s, success, "mean")
            low[at.value()] = _first_number(j, s, gripper, "min")
            high[at.value()] = _first_number(j, s, gripper, "max")
    var c_won = p.stats.add_column("stats/" + success + "/mean", MX_FLOAT)
    var c_low = p.stats.add_column("stats/" + gripper + "/min", MX_FLOAT)
    var c_high = p.stats.add_column("stats/" + gripper + "/max", MX_FLOAT)
    for r in range(p.plain.rows()):
        _put_real(p.stats, c_won, won[r])
        _put_real(p.stats, c_low, low[r])
        _put_real(p.stats, c_high, high[r])
    p.stats.check()
    return p^


def dataset_of(path: String) -> String:
    """The LeRobot dataset a file of it lies in ("": it isn't in one)."""
    var p = path
    for _ in range(7):
        var cut = p.rfind("/").or_else(-1)
        if cut <= 0:
            return ""
        var up = String(p[byte=:cut])
        p = up
        if is_lerobot(p):
            return p
    return ""


comptime MEASURED = "measured"
comptime TOLD = "told"


def episode_series(data_file: String, episode: Int) raises -> TimeSeries:
    """The gripper of one episode over its own time (from 0): what the robot measured, and what it was told, from the frames in
    `data_file` (a data_file cell). Reads those columns of that one file. No columns when the dataset names no gripper."""
    var root = dataset_of(data_file)
    if root == "":
        raise Error(file_name(data_file) + " isn't in a LeRobot dataset")
    if not _is_own(libc.realpath(root), data_file):
        raise Error(file_name(data_file) + " isn't a file of this dataset")
    var j = Json.parse(_own_text(libc.realpath(root), "meta/info.json", INFO_MOST))
    var names = gripper_features(_features(j))
    if len(names) == 0:
        return TimeSeries(List[Float64]())
    var want: List[String] = ["episode_index", "timestamp"]
    want.extend(names.copy())
    var t = _read(data_file, _present(want, parquet_columns(data_file)))
    var ep = t.column("episode_index")
    var at = t.column("timestamp")
    var rows = List[Int]()
    var times = List[Float64]()
    for r in range(t.rows()):
        if not t.is_null(ep, r) and Int(t.get(ep, r)) == episode and _finite(_real(t, at, r)):
            rows.append(r)
            times.append(_real(t, at, r))
    var out = TimeSeries(times^)
    for name in names:
        var c = t.index(name)
        if c < 0:
            continue
        var v = List[Float64](capacity=len(rows))
        for r in rows:
            v.append(_real(t, c, r))
        out.add(String(name.removeprefix("observation.")), v^)
    if len(out.names) == 2 and not out.names[0].startswith("action") and out.names[1].startswith("action"):
        out.names = [MEASURED, TOLD]  # (the usual pair, in words that fit a card called "gripper")
    return out^


def read_lerobot(folder: String, ctl: JobCtl = JobCtl()) raises -> LeRobotFleet:
    """The dataset's episodes as a table (see the header). Reads meta/ only."""
    var root = libc.realpath(folder)
    if root == "":
        raise Error(folder + " isn't there")
    var out = LeRobotFleet(root)
    var j: Json
    try:
        j = Json.parse(_own_text(root, "meta/info.json", INFO_MOST))
    except e:
        raise Error(root + " isn't a LeRobot dataset: meta/info.json: " + String(e))
    var version = j.text(j.get(0, "codebase_version"))
    var v2 = version == "v2" or version.startswith("v2.")
    if not (v2 or version == "v3" or version.startswith("v3.")):
        raise Error(root + " is a LeRobot " + version + " dataset: v2 and v3 open here")
    out.version = version
    out.fps = j.real(j.get(0, "fps"))
    if not (FPS_LEAST <= out.fps <= FPS_MOST):  # (seconds are frames over this: they stay numbers)
        raise Error(root + "/meta/info.json has no frame rate (fps) from 0.1 to 10,000")
    out.robot = j.text(j.get(0, "robot_type"))
    var data_path = j.text(j.get(0, "data_path"), "data/chunk-{chunk_index:03d}/file-{file_index:03d}.parquet")
    var video_path = j.text(j.get(0, "video_path"))
    if v2:  # (its files are named by chunk and episode: a chunk and a file, one episode each)
        data_path = _v3_names(data_path)
        video_path = _v3_names(video_path)
    var features = _features(j)
    var files = List[String]()
    if v2:
        files.append(root + "/meta/episodes.jsonl")
        if not _is_own(root, files[0]):
            raise Error(root + " has no meta/episodes.jsonl: nothing says which episodes it holds")
    else:
        _parquets(root, root + "/meta/episodes", files)
        if len(files) == 0:
            raise Error(root + " has no meta/episodes/*.parquet: nothing says which episodes it holds")
    ctl.add_total(len(files))
    var have = _v2_columns(root, features) if v2 else parquet_columns(files[0])
    if not ("episode_index" in have and "length" in have):
        raise Error(files[0] + " has no episode_index and length")

    # which feature says what
    for f in features:
        if out.success == "" and "success" in f.name.lower() and f.values == 1 and f.dtype != "video" and "stats/" + f.name + "/mean" in have:
            out.success = f.name
    for name in gripper_features(features):
        if out.gripper == "" and "stats/" + name + "/min" in have and "stats/" + name + "/max" in have:
            out.gripper = name
    var plain: List[String] = ["episode_index", "length", "data/chunk_index", "data/file_index"]
    var keys = List[String]()
    for f in features:
        if f.dtype == "video":
            if video_path != "" and "videos/" + f.name + "/from_timestamp" in have:
                keys.append(f.name)
                for part in ["chunk_index", "file_index", "from_timestamp", "to_timestamp"]:
                    plain.append("videos/" + f.name + "/" + part)
            else:
                out.skipped.append(SkippedFeature(f.name, f.dtype, "meta/episodes doesn't say where its clips are"))
    var stats = List[String]()
    if out.success != "":
        stats.append("stats/" + out.success + "/mean")
    if out.gripper != "":
        stats.append("stats/" + out.gripper + "/min")
        stats.append("stats/" + out.gripper + "/max")
    var extras = List[String]()  # (the dataset's own: not LeRobot's bookkeeping, nor what's read above)
    for name in have:
        if not ("/" in name or name in plain or name == "tasks" or name == "task" or name == "dataset_from_index" or name == "dataset_to_index"):
            extras.append(name)

    var parts = List[_Part]()
    if v2:
        parts.append(_v2_part(root, j.number(j.get(0, "chunks_size"), 1000), out.success, out.gripper, out.skipped, ctl))
        ctl.advance(1)
    for k in range(len(files) if not v2 else 0):
        ctl.check()
        if k > 0:
            have = parquet_columns(files[k])
        var p = _Part()
        p.plain = _read(files[k], _present(plain, have))
        if len(stats) > 0:
            try:
                p.stats = _read(files[k], _present(stats, have))
            except e:  # (an episode without them, in a file of thousands: the episodes still open)
                out.skipped.append(SkippedFeature(file_name(files[k]) + "'s statistics", "meta/episodes", String(e)))
        p.tasks = _read_tasks(files[k], have, p.plain.rows())
        if len(p.tasks) == 0 and ("tasks" in have or "task" in have):
            out.skipped.append(SkippedFeature(file_name(files[k]) + "'s tasks", "meta/episodes", "its lists of tasks can't be read"))
        if k == 0:  # (one at a time: a column of a kind the engine has none for is named, the others stay)
            var kept = List[String]()
            for name in extras:
                try:
                    if _read(files[k], [name]).kind(0) == MX_VECTOR:
                        raise Error("a list of numbers")
                    kept.append(name)
                except e:
                    var said = String(e)
                    out.skipped.append(SkippedFeature(name, "meta/episodes", "lists of lists aren't read" if "list of lists" in said else said))
            extras = kept^
        if len(extras) > 0:
            p.extra = _read(files[k], _present(extras, have))
        parts.append(p^)
        ctl.advance(1)

    # the table
    var t = Table.empty()
    var c_episode = t.add_column("episode", MX_INT)
    var c_task = t.add_column("task", MX_TEXT)
    var c_success = t.add_column("success", MX_BOOL) if out.success != "" else -1
    var c_length = t.add_column("length", MX_INT)
    var c_seconds = t.add_column("seconds", MX_FLOAT)
    var c_min = -1
    var c_max = -1
    var c_range = -1
    if out.gripper != "":
        c_min = t.add_column("gripper_min", MX_FLOAT)
        c_max = t.add_column("gripper_max", MX_FLOAT)
        c_range = t.add_column("gripper_range", MX_FLOAT)
    var c_extra = List[Int]()
    var x_names = List[String]()
    for name in extras:
        var x = parts[0].extra.index(name)
        c_extra.append(t.add_column(_free_name(t, name), parts[0].extra.kind(x), parts[0].extra.scale(x)))
        x_names.append(name)
    var cams = List[_Camera]()
    for key in keys:
        try:
            _ = _in_dataset(video_path, key, 0, 0)
            var name = _free_name(t, _short(key))
            cams.append(_Camera(key, t.add_column(name, MX_TEXT)))
            out.cameras.append(name)
        except e:
            out.skipped.append(SkippedFeature(key, "video", "info.json's video_path isn't a path inside the dataset"))
    var c_data = t.add_column("data_file", MX_TEXT)
    var data_files = Dict[Int, String]()
    var by_index = Dict[Int, String]()
    var by_index_read = False
    var lost = List[Int](length=len(cams) + 1, fill=0)  # episodes whose file has no possible number, a camera each, then data
    var low = Float64.MAX
    var high = -Float64.MAX
    for k in range(len(parts)):
        ref p = parts[k]
        var e_ep = p.plain.column("episode_index")
        var e_len = p.plain.column("length")
        var e_chunk = p.plain.index("data/chunk_index")
        var e_file = p.plain.index("data/file_index")
        var s_won = p.stats.index("stats/" + out.success + "/mean")
        var s_min = p.stats.index("stats/" + out.gripper + "/min")
        var s_max = p.stats.index("stats/" + out.gripper + "/max")
        for i in range(len(p.tasks)):
            if p.tasks[i].kind(0) != MX_TEXT and not by_index_read:
                by_index = _tasks_by_index(root)
                by_index_read = True
        var at = List[Tuple[Int, Int, Int, Int]]()
        for cam in cams:
            if v2:  # (the whole file is the episode's)
                at.append((e_chunk, e_file, -1, -1))
                continue
            var v = "videos/" + cam.key + "/"
            at.append((p.plain.index(v + "chunk_index"), p.plain.index(v + "file_index"), p.plain.index(v + "from_timestamp"), p.plain.index(v + "to_timestamp")))
        var x_at = List[Int]()
        for i in range(len(x_names)):
            var x = p.extra.index(x_names[i])
            x_at.append(x if x >= 0 and p.extra.kind(x) == t.kind(c_extra[i]) and p.extra.scale(x) == t.scale(c_extra[i]) else -1)
        for r in range(p.plain.rows()):
            if p.plain.is_null(e_ep, r):
                raise Error(files[k] + ": row " + String(r) + " has no episode_index")
            t.append(c_episode, p.plain.get(e_ep, r))
            var said = False
            for i in range(len(p.tasks)):
                ref w = p.tasks[i]
                if said or w.is_null(0, r):
                    continue
                if w.kind(0) == MX_TEXT:
                    t.append_text(c_task, w.text_of(0, Int(w.get(0, r))))
                    said = True
                elif 0.0 <= _real(w, 0, r) < LAST_S:
                    var words = by_index.get(Int(_real(w, 0, r)))
                    if words:
                        t.append_text(c_task, words.value())
                        said = True
            if not said:
                t.append_null(c_task)
            if c_success >= 0:
                var won = _real(p.stats, s_won, r)
                if not _finite(won):
                    t.append_null(c_success)
                else:
                    t.append(c_success, Int64(1 if won > 0.0 else 0))
            if p.plain.is_null(e_len, r):
                t.append_null(c_length)
                t.append_null(c_seconds)
            else:
                t.append(c_length, p.plain.get(e_len, r))
                t.append_float(c_seconds, Float64(Int(p.plain.get(e_len, r))) / out.fps)
            if c_range >= 0:
                var a = _real(p.stats, s_min, r)
                var b = _real(p.stats, s_max, r)
                _put_real(t, c_min, a)
                _put_real(t, c_max, b)
                _put_real(t, c_range, b - a)
                if _finite(a) and a < low:
                    low = a
                if _finite(b) and b > high:
                    high = b
            for i in range(len(x_names)):
                var x = x_at[i]
                if x < 0 or p.extra.is_null(x, r):
                    t.append_null(c_extra[i])
                elif t.kind(c_extra[i]) == MX_TEXT:
                    t.append_text(c_extra[i], p.extra.text_of(x, Int(p.extra.get(x, r))))
                elif t.kind(c_extra[i]) == MX_FLOAT:
                    t.append_float(c_extra[i], p.extra.get_float(x, r))
                else:
                    t.append(c_extra[i], p.extra.get(x, r))
            for i in range(len(cams)):
                var start = _real(p.plain, at[i][2], r)
                var end = _real(p.plain, at[i][3], r)
                var chunk = _number(p.plain, at[i][0], r)
                var file = _number(p.plain, at[i][1], r)
                if chunk < 0 or file < 0 or not (v2 or 0.0 <= start < end < LAST_S):
                    t.append_null(cams[i].column)
                    lost[i] += 1
                    continue
                var key = cams[i].key
                var clip = _placed(root, video_path, key, chunk, file, cams[i].files)
                t.append_text(cams[i].column, clip if v2 else with_span(clip, start, end))
            var chunk = _number(p.plain, e_chunk, r)
            var file = _number(p.plain, e_file, r)
            if chunk < 0 or file < 0:
                t.append_null(c_data)
                lost[len(cams)] += 1
            else:
                t.append_text(c_data, _placed(root, data_path, "", chunk, file, data_files))
    t.check()
    for i in range(len(lost)):
        if lost[i] > 0:
            out.skipped.append(SkippedFeature(cams[i].key if i < len(cams) else String("data_file"), "meta/episodes", grouped(lost[i]) + (" episode doesn't" if lost[i] == 1 else " episodes don't")
                                              + " say which file, or which part of it, in numbers a file can have"))
    if 1e-12 < high - low < 1e15:  # (less isn't a gripper that moved: no rule, and no episode is called still for it)
        out.tiny = _three_digits((high - low) * TINY)
    out.episodes = t^.share()

    # what isn't in it
    for f in features:
        if f.name == out.success or f.name == out.gripper or f.dtype == "video" or "," + f.name + "," in CLOCKS:
            continue
        var kind = f.dtype + (" × " + String(f.values) if f.values > 1 else "")
        var why = String("each frame's own, in data/: not read to list the episodes")
        if "gripper_position" in f.name.lower() and out.gripper != "":
            why = "another gripper reading: gripper_min, _max and _range are " + out.gripper + "'s"
        elif "success" in f.name.lower() and out.success != "":
            why = "another success flag: success is " + out.success + "'s"
        out.skipped.append(SkippedFeature(f.name, kind, why))
    return out^


def _free_name(t: Table, name: String) -> String:
    """`name`, or name_2, … when the table has it."""
    var out = name
    var n = 2
    while t.index(out) >= 0:
        out = name + "_" + String(n)
        n += 1
    return out


def _three_digits(v: Float64) -> Float64:
    """v rounded to three digits (0.1, 8.53): a rule a person can read. A number past what a power of ten can bring to three digits
    (or none at all) stays as it is."""
    if not (1e-300 < v < 1e300):
        return v
    var p = 1.0
    while v * p < 100.0:
        p *= 10.0
    while v * p >= 1000.0:
        p /= 10.0
    return Float64(Int(v * p + 0.5)) / p

# mojoui.fleet: a folder of ROS 2 bags as a fleet in one sheet (goal 68 M4). Every bag (mojoui.bag: a rosbag2 folder,
# an .mcap or a .db3) is a run; the fleet is four tables and a story:
#   runs     one row per run: run, robot, duration_s, distance_m, stops, stopped_s, topics, cameras, messages, start_s,
#            bag_dir (absolute), splits (files read), bytes, start_ns, end_ns, skipped_topics, skipped ("topic (reason); …")
#   moments  every run at 10 Hz, every topic joined on time (each topic's last message at or before the moment):
#            run, robot, time_s (the bag's clock), t (seconds into the run), speed, turn_rate, x, y, moved_m, person_m,
#            then each topic's number fields as <topic>.<field> (empty where a run lacks that topic),
#            (only while something is recorded: where nothing is for over GAP_S, 5 s, there are no moments from the last
#            message to the next one, and a stop doesn't run across; a moment after a gap holds a topic's value from before
#            it until that topic speaks again; "recorded" counts topics that aren't joined, a camera's too, by the file's
#            own index: an .mcap written without message indexes says only each chunk's first and last time)
#            then t_ns (the moment's exact time on the bag's log clock) and bag_file (the split file holding it, absolute)
#   stops    one row per half-second a robot stood still (speed under 0.05 m/s): run, robot, t, stopped_for, moved_m,
#            person_m, turn_rate, time_s — the rows a person labels to teach Learn (mojoui.learn) why robots stop,
#            then t_start_ns, t_end_ns (exact) and bag_file (where it starts)
#   skipped  one row per topic that couldn't be decoded: run, topic, type, encoding, reason, messages (never silent)
#   story.json  the starter (mojoui.starter) that opens them: the runs as the sheet, a few questions in SQL
#
#   var f = read_fleet("~/bags", ctl)            # ctl: a JobCtl (progress: one step a bag)
#   f.write("~/bags/fleet")                     # runs.csv, moments.csv, stops.csv, skipped.csv, story.json (nothing else, nowhere else)
#   f.runs[k].cameras                           # its camera topics; camera_video(Bag.open(f.runs[k].path), …) makes each a video
#
# Where the numbers come from (in order, the first a run has): speed and turn_rate from nav_msgs/Odometry's twist, else
# a geometry_msgs/Twist command (cmd_vel); x, y from Odometry's pose, else a JSON telemetry topic's robot_x/robot_y,
# else a PoseWithCovarianceStamped; person_m is the nearest of a JSON topic's participant<N>_x/_y to the robot (empty
# when a run has none). A run's robot is its folder's name up to the first "_" (r2b_galileo → r2b): name folders
# robot_run to say which robot it was. TF, camera calibration and picture topics aren't joined (cameras are videos).

from std.math import sqrt, isnan
from std.os import makedirs
from std.os.path import isdir, exists
from omxcore import Table, SharedTable, JobCtl, TEXT as MX_TEXT, DECIMAL as MX_DECIMAL, INT as MX_INT
from mojoui.bag import Bag, BagTable, is_bag_file, is_mcap, is_db3, inside_folder, BAG_INT, BAG_FLOAT, BAG_TEXT
from mojoui.folder import Names, names_in, odd_path, shut_path, left_words
from mojoui.sheet import Sheet
from mojoui import libc
from mojoui.json import json_string

comptime HZ = 10  # moments a second
comptime GAP_S = 5  # nothing recorded for longer: no moments there
comptime STILL = 0.05  # m/s: under this a robot stands still
comptime LONGEST_S = 24 * 3600  # one run's most: a bag claiming more is refused (a wrong clock, or a file made to fill the memory)
comptime SKIPPED_SAID = 100  # topics named in a run's "skipped" (the skipped table has every one)
comptime STOP_ROWS = 5  # a stop row: this many moments (half a second) standing still


@fieldwise_init
struct SkippedTopic(Copyable, Movable):
    """A topic of a run that couldn't be decoded, and why."""
    var topic: String
    var type: String
    var encoding: String
    var reason: String  # protobuf, xcdr2, wstring, unknown encoding: …
    var messages: Int


struct Run(Copyable, Movable):
    var name: String
    var robot: String
    var path: String  # absolute
    var bag_dir: String  # the bag's folder (a loose file's: the folder it is in)
    var splits: Int  # files read
    var bytes: Int
    var start_ns: Int
    var end_ns: Int
    var distance: Float64
    var stops: Int  # stretches of standing still at least half a second long
    var stopped_s: Float64
    var topics: Int
    var cameras: List[String]
    var messages: Int
    var skipped: List[SkippedTopic]

    def __init__(out self, name: String, path: String):
        self.name = name
        var cut = name.find("_").or_else(-1)
        self.robot = String(name[byte=:cut]) if cut > 0 else name
        self.path = path
        self.bag_dir = path if isdir(path) else String(path[byte = : max(path.rfind("/").or_else(-1), 0)])
        self.splits = 0
        self.bytes = 0
        self.start_ns = 0
        self.end_ns = 0
        self.distance = 0.0
        self.stops = 0
        self.stopped_s = 0.0
        self.topics = 0
        self.cameras = List[String]()
        self.messages = 0
        self.skipped = List[SkippedTopic]()

    def skipped_text(self) -> String:
        var out = String("")
        for k in range(min(len(self.skipped), SKIPPED_SAID)):
            out += ("; " if out != "" else "") + self.skipped[k].topic + " (" + self.skipped[k].reason + ")"
        if len(self.skipped) > SKIPPED_SAID:
            out += "; and " + String(len(self.skipped) - SKIPPED_SAID) + " more"
        return out


@fieldwise_init
struct _Col(Copyable, Movable):
    var name: String  # <topic>.<field>
    var table: Int  # which of the run's tables
    var col: Int  # its column there


def _short(topic: String) -> String:
    """/chassis/odom → chassis_odom (a column's prefix)."""
    var t = String(topic.lstrip("/"))
    return t.replace("/", "_")


def _keep_field(name: String) -> Bool:
    if name == "t_ns" or "covariance" in name or name.startswith("header.") or ".header." in name or name == "item":
        return False
    return True


def _is_joined(tp_type: String, name: String) -> Bool:
    """The topics joined into moments: not pictures, calibration or TF (their own tables / videos)."""
    if "CompressedImage" in tp_type or tp_type.endswith("/Image") or "CameraInfo" in tp_type or "TFMessage" in tp_type or "PointCloud2" in tp_type:
        return False
    return True


struct Fleet(Movable):
    var folder: String
    var runs: List[Run]
    var runs_table: SharedTable
    var moments: SharedTable
    var stops: SharedTable
    var skipped: SharedTable
    var problems: List[String]  # bags that didn't read, and files left out of one that did

    def __init__(out self, folder: String):
        self.folder = folder
        self.runs = List[Run]()
        self.runs_table = Table.empty().share()
        self.moments = Table.empty().share()
        self.stops = Table.empty().share()
        self.skipped = Table.empty().share()
        self.problems = List[String]()

    def write(self, dest: String, videos: List[String] = List[String](), firsts: List[Float64] = List[Float64]()) raises:
        """runs.csv, moments.csv, stops.csv, skipped.csv and story.json in dest (made if missing); videos: the hero run's cameras
        (paths relative to dest), each linked by time to the moments (firsts: its first picture's time_s)."""
        makedirs(dest, exist_ok=True)
        Sheet(self.runs_table, False).write_csv(dest + "/runs.csv")
        Sheet(self.moments, False).write_csv(dest + "/moments.csv")
        Sheet(self.stops, False).write_csv(dest + "/stops.csv")
        Sheet(self.skipped, False).write_csv(dest + "/skipped.csv")
        with open(dest + "/story.json", "w") as f:
            f.write(self.story(videos, firsts))

    def hero(self) -> String:
        """The run the story opens on: the first with a camera and people's places, else the first with a camera."""
        var first = String("")
        for r in self.runs:
            if len(r.cameras) > 0 and first == "":
                first = r.name
        return first if first != "" else (self.runs[0].name if len(self.runs) > 0 else "")

    def story(self, videos: List[String] = List[String](), firsts: List[Float64] = List[Float64]()) -> String:
        var names = List[String]()
        for r in self.runs:
            names.append(r.name)
        var q = List[Tuple[String, String, String]]()
        q.append(("stood_still", "Which runs stood still the longest, and how often did they stop?",
                  "SELECT run, robot, stopped_s, stops, duration_s FROM runs ORDER BY stopped_s DESC"))
        q.append(("person_near", "When was a person within 1.5 m of the robot?",
                  "SELECT run, robot, t, person_m, speed, t_ns, bag_file FROM moments WHERE person_m < 1.5 ORDER BY person_m"))
        q.append(("speed_by_robot", "How fast does each robot go when it moves?",
                  "SELECT robot, COUNT(*) AS moments, AVG(speed) AS speed FROM moments WHERE speed > 0.05 GROUP BY robot ORDER BY speed DESC"))
        q.append(("stops_by_run", "Where are the stops?", "SELECT run, COUNT(*) AS half_seconds, MIN(person_m) AS nearest_person FROM stops GROUP BY run ORDER BY half_seconds DESC"))
        var s = String("{\n  \"title\": ") + json_string("A fleet of " + String(len(self.runs)) + " robot runs") + ",\n"
        s += "  \"start\": \"Open the fleet\",\n"
        s += "  \"lead\": " + json_string("Every bag in " + self.folder + " as a run: the runs, every topic joined on time (moments), and the half-seconds each robot stood still (stops). Label 20 stops and Learn names the cause of the rest.") + ",\n"
        s += "  \"credit\": " + json_string("Runs: " + ", ".join(names) + ". Read by mojoui.bag (no ROS).") + ",\n"
        s += "  \"license\": \"as the bags' own (see ATTRIBUTION.txt beside them)\",\n  \"source\": " + json_string(self.folder) + ",\n"
        s += "  \"hero\": " + json_string(self.hero()) + ",\n"
        s += "  \"sheet\": \"runs.csv\",\n  \"tables\": [\"moments.csv\", \"stops.csv\"],\n"
        var links = String("\"runs.run = moments.run\", \"runs.run = stops.run\"")
        var vids = String("")
        for i in range(len(videos)):
            var file = String(videos[i][byte = videos[i].rfind("/").or_else(-1) + 1 :])
            vids += ("," if i > 0 else "") + json_string(videos[i])
            # (one cursor: a moment's time_s on the bag's clock, the video's t from its first picture)
            links += ", " + json_string("moments.time_s ~ " + file + ".t " + String(-firsts[i]))
        s += "  \"videos\": [" + vids + "],\n"
        s += "  \"links\": [" + links + "],\n"
        s += "  \"questions\": [\n"
        for i in range(len(q)):
            s += "    {\"name\": " + json_string(q[i][0]) + ", \"question\": " + json_string(q[i][1]) + ", \"sql\": " + json_string(q[i][2]) + "}" + ("," if i < len(q) - 1 else "") + "\n"
        s += "  ]\n}\n"
        return s


def _is_bag(path: String) -> Bool:
    """path is one bag: an .mcap or .db3 file, or a rosbag2 folder (it has a metadata.yaml, or its files carry its name:
    walk/walk_0.mcap; other loose files in a folder are a run each)."""
    if not isdir(path):
        return exists(path) and is_bag_file(path)
    var whole = String(path.rstrip("/"))
    var first = String(whole[byte = whole.rfind("/").or_else(-1) + 1 :]) + "_0."
    var files = False
    var metadata = False
    var named = False
    try:
        var here = names_in(path)
        for s in here.names:
            files = files or is_bag_file(s)
            metadata = metadata or s == "metadata.yaml"
            named = named or s == first + "mcap" or s == first + "db3"
        for s in here.odd:  # (a bag's own file all the same: bag_splits says what is wrong with its name)
            files = files or is_bag_file(s)
    except:
        return False
    return files and (metadata or named)


def _holds_bag_file(folder: String) raises -> Bool:
    """An .mcap or .db3 lies in the folder (its path as it is: nothing is cut here). Raises when it can't be opened."""
    var here = names_in(folder)
    for s in here.names:
        if is_bag_file(s):
            return True
    for s in here.odd:
        if is_bag_file(s):
            return True
    return False


def _absolute(path: String) -> String:
    """path from the root, without links, "." or ".." (as given when there's no such path: reading it says so)."""
    var real = libc.realpath(path)
    return real if real != "" else path


def bag_folders(folder: String) -> List[String]:
    """The bags in folder: its subfolders holding an .mcap or .db3, and its own .mcap / .db3 files, by name. A bag
    itself (its files' own folder, or one file) is the one bag."""
    var left_out = List[String]()
    return bag_folders(folder, left_out)


def bag_folders(folder: String, mut left_out: List[String]) -> List[String]:
    """The same; a bag whose name isn't text and a folder that can't be opened go to left_out, in words for the list of what
    wasn't read."""
    var out = List[String]()
    if _is_bag(folder):
        out.append(folder)
        return out^
    var here: Names
    try:
        here = names_in(folder)
    except:
        left_out.append(shut_path(folder))
        return out^
    var base = String(folder.rstrip("/")) + "/"
    for n in here.names:
        var p = base + n
        try:
            if _holds_bag_file(p) if isdir(p) else is_bag_file(n):
                out.append(p)
        except:
            left_out.append(shut_path(p))
    for i in range(len(here.odd)):
        var p = base + here.raw[i]
        try:
            if _holds_bag_file(p) if isdir(p) else is_bag_file(here.odd[i]):
                left_out.append(odd_path(base + here.odd[i]))
        except:
            left_out.append(shut_path(base + here.odd[i]))
    return out^


struct _RunData(Movable):
    var run: Run
    var tables: List[BagTable]
    var cols: List[_Col]
    var times: List[Int]  # the moments' clock (ns)
    var files: List[String]  # the split file holding each moment
    var speed: List[Float64]
    var turn: List[Float64]
    var x: List[Float64]
    var y: List[Float64]
    var moved: List[Float64]
    var person: List[Float64]

    def __init__(out self, var run: Run):
        self.run = run^
        self.tables = List[BagTable]()
        self.cols = List[_Col]()
        self.times = List[Int]()
        self.files = List[String]()
        self.speed = List[Float64]()
        self.turn = List[Float64]()
        self.x = List[Float64]()
        self.y = List[Float64]()
        self.moved = List[Float64]()
        self.person = List[Float64]()


def _nan() -> Float64:
    return Float64(0) / Float64(0)


def _asof(t: BagTable, c: Int, times: List[Int]) -> List[Float64]:
    """Column c's value at each time: its last row at or before it (NaN before the first)."""
    var out = List[Float64](capacity=len(times))
    var ts = t.ints[t.slot[0]].copy()
    var k = -1
    for tm in times:
        while k + 1 < t.rows and Int(ts[k + 1]) <= tm:
            k += 1
        out.append(t.float_at(c, k) if k >= 0 else _nan())
    return out^


def _mark[T: Intable & ImplicitlyCopyable](mut recorded: List[Bool], times: List[T], start: Int, end: Int, step: Int):
    for x in times:
        var t = Int(x)
        if start <= t <= end:
            recorded[min((t - start + step - 1) // step, len(recorded) - 1)] = True


def _after_gap(times: List[Int], j: Int) -> Bool:
    """Moment j isn't the one right after j - 1: nothing was recorded between them."""
    return j > 0 and times[j] - times[j - 1] > 1_000_000_000 // HZ


def _read_run(path: String, mut problems: List[String]) raises -> _RunData:
    var whole = String(path.rstrip("/"))
    var base = String(whole[byte = whole.rfind("/").or_else(-1) + 1 :])
    var name = base
    if is_mcap(base):
        name = String(base[byte = : base.byte_length() - 5])  # (ascii: is_mcap: its suffix)
    elif is_db3(base):
        name = String(base[byte = : base.byte_length() - 4])  # (ascii: is_db3: its suffix)
    var bag = Bag.open(path)
    var length = bag.end_ns - bag.start_ns  # (both 0 or more: Bag.open)
    if length > LONGEST_S * 1_000_000_000:
        var tenths = (length + 359_999_999_999) // 360_000_000_000  # (rounded up: never "24.0 hours, more than 24")
        raise Error(path + " covers " + String(tenths // 10) + "." + String(tenths % 10) + " hours from its first message to its last, more than the 24 hours one run may (a message with a wrong time? else record it in parts)")
    var run = Run(name, path)
    run.start_ns = bag.start_ns
    run.end_ns = bag.end_ns
    run.topics = len(bag.topics)
    run.splits = len(bag.files)
    run.bytes = bag.bytes()
    problems.extend(bag.problems.copy())
    var want = List[Int]()
    var names = List[String]()
    for k in range(len(bag.topics)):
        ref tp = bag.topics[k]
        run.messages += tp.count
        if tp.is_camera() and tp.unread == "" and not (tp.name in run.cameras):
            run.cameras.append(tp.name)
        var why = tp.unread
        if why == "" and _is_joined(tp.type, tp.name):
            if tp.name in names:  # (its columns are the first's: a definition that changed between splits, a second type)
                why = "a second definition of the topic (" + tp.type + ")"
            else:
                names.append(tp.name)
                want.append(k)
        if why != "":
            run.skipped.append(SkippedTopic(tp.name, tp.type, tp.encoding, why, tp.count))
    var tables = bag.tables(want)
    for i in range(len(want)):  # (what only the messages show: XCDR2, a message that doesn't decode)
        if tables[i].note != "":
            ref tp = bag.topics[want[i]]
            run.skipped.append(SkippedTopic(tp.name, tp.type, tp.encoding, tables[i].note, tp.count))
    var d = _RunData(run^)
    for _ in range(len(tables)):
        var tb = tables.pop(0)
        if tb.note == "":
            d.tables.append(tb^)
    var step = 1_000_000_000 // HZ
    var recorded = List[Bool](length=length // step + 1, fill=False)  # the first moment at or after a message
    _mark(recorded, bag.times(GAP_S * 1_000_000_000), bag.start_ns, bag.end_ns, step)
    for i in range(len(d.tables)):
        _mark(recorded, d.tables[i].ints[d.tables[i].slot[0]], bag.start_ns, bag.end_ns, step)
    var gap_from = 0
    var gap_to = 0
    for k in range(len(recorded)):  # (counted, not added up: the last step can't run past what a time holds)
        if not recorded[k]:
            if gap_to < k:  # (the next one recorded)
                gap_from = k - 1
                gap_to = k
                while gap_to < len(recorded) and not recorded[gap_to]:
                    gap_to += 1
            if gap_to - gap_from > GAP_S * HZ:
                continue
        var t = bag.start_ns + k * step
        d.times.append(t)
        d.files.append(bag.file_at(t))
    var n = len(d.times)
    # (the motion: Odometry, else a Twist command; the place: Odometry, else telemetry JSON, else an AMCL pose)
    var have_speed = False
    var have_xy = False
    for i in range(len(d.tables)):
        ref tb = d.tables[i]
        var vx = tb.index("twist.twist.linear.x")
        if vx > 0 and tb.index("twist.twist.angular.z") > 0 and not have_speed:
            d.speed = _asof(tb, vx, d.times)
            d.turn = _asof(tb, tb.index("twist.twist.angular.z"), d.times)
            have_speed = True
        var px = tb.index("pose.pose.position.x")
        if px > 0 and tb.index("pose.pose.position.y") > 0 and not have_xy and "Odometry" in tb.type:
            d.x = _asof(tb, px, d.times)
            d.y = _asof(tb, tb.index("pose.pose.position.y"), d.times)
            have_xy = True
    for i in range(len(d.tables)):
        ref tb = d.tables[i]
        if not have_speed and tb.index("linear.x") > 0 and tb.index("angular.z") > 0 and "Twist" in tb.type:
            d.speed = _asof(tb, tb.index("linear.x"), d.times)
            d.turn = _asof(tb, tb.index("angular.z"), d.times)
            have_speed = True
        if not have_xy and tb.index("robot_x") > 0 and tb.index("robot_y") > 0:
            d.x = _asof(tb, tb.index("robot_x"), d.times)
            d.y = _asof(tb, tb.index("robot_y"), d.times)
            have_xy = True
    for i in range(len(d.tables)):
        ref tb = d.tables[i]
        if not have_xy and tb.index("pose.pose.position.x") > 0 and tb.index("pose.pose.position.y") > 0:
            d.x = _asof(tb, tb.index("pose.pose.position.x"), d.times)
            d.y = _asof(tb, tb.index("pose.pose.position.y"), d.times)
            have_xy = True
    if not have_speed:
        d.speed = List[Float64](length=n, fill=_nan())
        d.turn = List[Float64](length=n, fill=_nan())
    if not have_xy:
        d.x = List[Float64](length=n, fill=_nan())
        d.y = List[Float64](length=n, fill=_nan())
    for i in range(n):
        d.speed[i] = abs(d.speed[i])
    # (the nearest person: a JSON topic's participant<N>_x/_y)
    d.person = List[Float64](length=n, fill=_nan())
    for i in range(len(d.tables)):
        ref tb = d.tables[i]
        var k = 1
        while tb.index("participant" + String(k) + "_x") > 0 and tb.index("participant" + String(k) + "_y") > 0:
            var px = _asof(tb, tb.index("participant" + String(k) + "_x"), d.times)
            var py = _asof(tb, tb.index("participant" + String(k) + "_y"), d.times)
            for j in range(n):
                var dist = sqrt((px[j] - d.x[j]) * (px[j] - d.x[j]) + (py[j] - d.y[j]) * (py[j] - d.y[j]))
                if not isnan(dist) and (isnan(d.person[j]) or dist < d.person[j]):
                    d.person[j] = dist
            k += 1
    # (distance: the sum of the steps between moments where the place is known)
    var moved = 0.0
    for j in range(n):
        if j > 0 and not isnan(d.x[j]) and not isnan(d.x[j - 1]):
            moved += sqrt((d.x[j] - d.x[j - 1]) * (d.x[j] - d.x[j - 1]) + (d.y[j] - d.y[j - 1]) * (d.y[j] - d.y[j - 1]))
        d.moved.append(moved)
    d.run.distance = moved
    # (stops: stretches of standing still at least STOP_ROWS moments long)
    var still = 0
    for j in range(n):
        if _after_gap(d.times, j):
            still = 0
        if not isnan(d.speed[j]) and d.speed[j] < STILL:
            still += 1
            if still == STOP_ROWS:
                d.run.stops += 1
            d.run.stopped_s += 1.0 / Float64(HZ)
        else:
            still = 0
    # (every other number field, as <topic>.<field>)
    for i in range(len(d.tables)):
        ref tb = d.tables[i]
        for c in range(1, tb.columns()):
            if tb.kinds[c] != BAG_TEXT and _keep_field(tb.names[c]):
                d.cols.append(_Col(_short(tb.topic) + "." + tb.names[c], i, c))
    return d^


def _dec(v: Float64, places: Int) -> Int64:
    var p = 1.0
    for _ in range(places):
        p *= 10.0
    return Int64(Int(v * p + (0.5 if v >= 0 else -0.5)))


def _put(mut t: Table, c: Int, v: Float64, places: Int) raises:
    if isnan(v) or v > 9e12 or v < -9e12:
        t.append_null(c)
    else:
        t.append(c, _dec(v, places))


def read_fleet(folder: String, ctl: JobCtl = JobCtl()) raises -> Fleet:
    """Every bag in folder, read and joined (see the header). A bag that doesn't read is skipped and said in problems."""
    var root = _absolute(folder)
    var left_out = List[String]()
    var paths = bag_folders(root, left_out)
    if len(paths) == 0:
        raise Error(folder + " holds no ROS 2 bags (folders with an .mcap or .db3 file, or such files)" + ("; " + left_words(left_out) if len(left_out) > 0 else String("")))
    var f = read_bags(folder, paths, ctl)
    f.problems.extend(left_out^)
    if len(f.runs) == 0:
        raise Error("no bag in " + folder + " could be read: " + "; ".join(f.problems))
    return f^


def read_bags(folder: String, paths: List[String], ctl: JobCtl = JobCtl()) raises -> Fleet:
    """These bags of folder as a fleet (the server's watch reads one at a time: hosts/fleet_ingest_main.mojo). None
    readable: a fleet of no runs, the reasons in problems."""
    var root = _absolute(folder)
    var f = Fleet(String(folder.rstrip("/")))
    ctl.add_total(len(paths))
    var data = List[_RunData]()
    for p in paths:
        try:
            if p != root and not isdir(p) and not inside_folder(p, root):  # (a loose file: a folder's own are bag_splits')
                raise Error("a link to a file outside the folder: not read")
            data.append(_read_run(p, f.problems))
        except e:
            f.problems.append(String(e) if p in String(e) else p + ": " + String(e))
        ctl.advance(1)
    # (the union of the runs' topic fields, in first-seen order)
    var names = List[String]()
    for di in range(len(data)):
        for c in data[di].cols:
            if not (c.name in names):
                names.append(c.name)
    # runs
    var rt = Table.empty()
    var r_run = rt.add_column("run", MX_TEXT)
    var r_robot = rt.add_column("robot", MX_TEXT)
    var r_dur = rt.add_column("duration_s", MX_DECIMAL, 1)
    var r_dist = rt.add_column("distance_m", MX_DECIMAL, 2)
    var r_stops = rt.add_column("stops", MX_INT)
    var r_still = rt.add_column("stopped_s", MX_DECIMAL, 1)
    var r_topics = rt.add_column("topics", MX_INT)
    var r_cams = rt.add_column("cameras", MX_INT)
    var r_msgs = rt.add_column("messages", MX_INT)
    var r_start = rt.add_column("start_s", MX_DECIMAL, 3)
    var r_dir = rt.add_column("bag_dir", MX_TEXT)
    var r_splits = rt.add_column("splits", MX_INT)
    var r_bytes = rt.add_column("bytes", MX_INT)
    var r_start_ns = rt.add_column("start_ns", MX_INT)
    var r_end_ns = rt.add_column("end_ns", MX_INT)
    var r_nskip = rt.add_column("skipped_topics", MX_INT)
    var r_skip = rt.add_column("skipped", MX_TEXT)
    var kt = Table.empty()
    var k_run = kt.add_column("run", MX_TEXT)
    var k_topic = kt.add_column("topic", MX_TEXT)
    var k_type = kt.add_column("type", MX_TEXT)
    var k_enc = kt.add_column("encoding", MX_TEXT)
    var k_reason = kt.add_column("reason", MX_TEXT)
    var k_msgs = kt.add_column("messages", MX_INT)
    for di in range(len(data)):
        ref d = data[di]
        rt.append_text(r_robot, d.run.robot)
        rt.append_text(r_run, d.run.name)
        rt.append(r_dur, _dec(Float64(d.run.end_ns - d.run.start_ns) / 1e9, 1))
        rt.append(r_dist, _dec(d.run.distance, 2))
        rt.append(r_stops, Int64(d.run.stops))
        rt.append(r_still, _dec(d.run.stopped_s, 1))
        rt.append(r_topics, Int64(d.run.topics))
        rt.append(r_cams, Int64(len(d.run.cameras)))
        rt.append(r_msgs, Int64(d.run.messages))
        rt.append(r_start, _dec(Float64(d.run.start_ns) / 1e9, 3))
        rt.append_text(r_dir, d.run.bag_dir)
        rt.append(r_splits, Int64(d.run.splits))
        rt.append(r_bytes, Int64(d.run.bytes))
        rt.append(r_start_ns, Int64(d.run.start_ns))
        rt.append(r_end_ns, Int64(d.run.end_ns))
        rt.append(r_nskip, Int64(len(d.run.skipped)))
        rt.append_text(r_skip, d.run.skipped_text())
        for s in d.run.skipped:
            kt.append_text(k_run, d.run.name)
            kt.append_text(k_topic, s.topic)
            kt.append_text(k_type, s.type)
            kt.append_text(k_enc, s.encoding)
            kt.append_text(k_reason, s.reason)
            kt.append(k_msgs, Int64(s.messages))
    rt.check()
    kt.check()
    # moments
    var mt = Table.empty()
    var m_run = mt.add_column("run", MX_TEXT)
    var m_robot = mt.add_column("robot", MX_TEXT)
    var m_time = mt.add_column("time_s", MX_DECIMAL, 3)
    var m_t = mt.add_column("t", MX_DECIMAL, 1)
    var m_speed = mt.add_column("speed", MX_DECIMAL, 3)
    var m_turn = mt.add_column("turn_rate", MX_DECIMAL, 3)
    var m_x = mt.add_column("x", MX_DECIMAL, 3)
    var m_y = mt.add_column("y", MX_DECIMAL, 3)
    var m_moved = mt.add_column("moved_m", MX_DECIMAL, 2)
    var m_person = mt.add_column("person_m", MX_DECIMAL, 2)
    var m_cols = List[Int]()
    for n in names:
        m_cols.append(mt.add_column(n, MX_DECIMAL, 4))
    var m_ns = mt.add_column("t_ns", MX_INT)
    var m_file = mt.add_column("bag_file", MX_TEXT)
    # stops
    var st = Table.empty()
    var s_run = st.add_column("run", MX_TEXT)
    var s_robot = st.add_column("robot", MX_TEXT)
    var s_t = st.add_column("t", MX_DECIMAL, 1)
    var s_for = st.add_column("stopped_for", MX_DECIMAL, 1)
    var s_moved = st.add_column("moved_m", MX_DECIMAL, 2)
    var s_person = st.add_column("person_m", MX_DECIMAL, 2)
    var s_turn = st.add_column("turn_rate", MX_DECIMAL, 3)
    var s_time = st.add_column("time_s", MX_DECIMAL, 3)
    var s_start_ns = st.add_column("t_start_ns", MX_INT)
    var s_end_ns = st.add_column("t_end_ns", MX_INT)
    var s_file = st.add_column("bag_file", MX_TEXT)
    for di in range(len(data)):
        ref d = data[di]
        var n = len(d.times)
        var vals = List[List[Float64]]()
        var where = List[Int]()  # names index → this run's value list (-1: it lacks it)
        for name in names:
            var found = -1
            for ci in range(len(d.cols)):
                if d.cols[ci].name == name:
                    found = len(vals)
                    vals.append(_asof(d.tables[d.cols[ci].table], d.cols[ci].col, d.times))
            where.append(found)
        var still = 0
        for j in range(n):
            if _after_gap(d.times, j):
                still = 0
            mt.append_text(m_run, d.run.name)
            mt.append_text(m_robot, d.run.robot)
            mt.append(m_time, _dec(Float64(d.times[j]) / 1e9, 3))
            mt.append(m_t, _dec(Float64(d.times[j] - d.run.start_ns) / 1e9, 1))
            _put(mt, m_speed, d.speed[j], 3)
            _put(mt, m_turn, d.turn[j], 3)
            _put(mt, m_x, d.x[j], 3)
            _put(mt, m_y, d.y[j], 3)
            _put(mt, m_moved, d.moved[j], 2)
            _put(mt, m_person, d.person[j], 2)
            for k in range(len(names)):
                if where[k] < 0:
                    mt.append_null(m_cols[k])
                else:
                    _put(mt, m_cols[k], vals[where[k]][j], 4)
            mt.append(m_ns, Int64(d.times[j]))
            mt.append_text(m_file, d.files[j])
            if not isnan(d.speed[j]) and d.speed[j] < STILL:
                still += 1
                if still % STOP_ROWS == 0:  # (a half-second of standing still: a stop row, at its first moment)
                    var j0 = j - STOP_ROWS + 1
                    var near = _nan()
                    var turn = 0.0
                    for q in range(j0, j + 1):
                        if not isnan(d.person[q]) and (isnan(near) or d.person[q] < near):
                            near = d.person[q]
                        turn += abs(d.turn[q]) if not isnan(d.turn[q]) else 0.0
                    st.append_text(s_run, d.run.name)
                    st.append_text(s_robot, d.run.robot)
                    st.append(s_t, _dec(Float64(d.times[j0] - d.run.start_ns) / 1e9, 1))
                    st.append(s_for, _dec(Float64(still - STOP_ROWS) / Float64(HZ), 1))
                    _put(st, s_moved, d.moved[j0], 2)
                    _put(st, s_person, near, 2)
                    st.append(s_turn, _dec(turn / Float64(STOP_ROWS), 3))
                    st.append(s_time, _dec(Float64(d.times[j0]) / 1e9, 3))
                    st.append(s_start_ns, Int64(d.times[j0]))
                    st.append(s_end_ns, Int64(min(d.times[j] + 1_000_000_000 // HZ, d.run.end_ns)))
                    st.append_text(s_file, d.files[j0])
            else:
                still = 0
        f.runs.append(d.run.copy())
    mt.check()
    st.check()
    f.runs_table = rt^.share()
    f.moments = mt^.share()
    f.stops = st^.share()
    f.skipped = kt^.share()
    return f^

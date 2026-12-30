# A picked episode (robotics round 2, L1): its part of a packed video cut into a clip (mojoui.clipcut), its gripper over time
# (mojoui.lerobotfleet.episode_series), and the keep / drop list with LeRobot's own command (mojoui.episodelist). Driven, and its numbers
# checked, by tests/test_episodewatch.py (ffprobe, pyarrow, a web server that counts what it sends, LeRobot itself).
#   scripts/mxbuild.sh tests/test_episodewatch.mojo -o build/l1/test_episodewatch
#   test_episodewatch watch PART DATA_FILE EPISODE | cancel PART | list SHEET.csv FOLDER ROOT | bound | open FILE
from std.ffi import external_call
from std.os import listdir, makedirs
from std.sys import argv
from std.testing import assert_equal, assert_true
from omxcore import JOB_RUNNING
from mojoui import libc
from mojoui.charts import fixed
from mojoui.clipcut import begin_cut, can_cut, clip_path, clips_dir, kept_clip
from mojoui.clock import now_ns
from mojoui.csvio import read_table
from mojoui.episodelist import EpisodeColumns, dataset_folder, delete_command, delete_config, list_job
from mojoui.hfdataset import hub_home
from mojoui.fleetjobs import watch_job
from mojoui.files import file_exists, file_size, keep_under, private_dir
from mojoui.sheet import Sheet
from mojoui.video import VideoSource


def watch(part: String, data_file: String, episode: Int) raises:
    for again in [False, True]:
        var job = watch_job(part, data_file, episode)
        while job.poll() == JOB_RUNNING:
            _ = libc.poll(0, 0, 2)
        var w = job.result()
        if again:
            assert_equal(kept_clip(part), w.clip if w.problem == "" and part != "" else "")
        print(("AGAIN " if again else "CLIP ") + w.clip + " " + fixed(w.clip_ms, 1) + " ms" + (" (" + w.problem + ")" if w.problem != "" else String("")))
        if not again:
            print("SERIES " + String(w.series.rows()) + " " + fixed(w.series_ms, 1) + " ms " + w.series_problem)
            for k in range(len(w.series.names)):
                var line = "CHANNEL " + w.series.names[k]
                for v in w.series.columns[k]:
                    line += " " + String(v)
                print(line)
            var line = String("TIMES")
            for v in w.series.times:
                line += " " + String(v)
            print(line)


def cancel(part: String) raises:
    """A row passed by: its cut stops, and leaves nothing behind."""
    assert_true(private_dir(clips_dir()))  # (the first time ever, the new folder waits for the disk itself: seconds on a busy USB disk)
    var job = watch_job(part, "", 0)
    _ = libc.poll(0, 0, 30)
    var t0 = now_ns()
    job.cancel()
    _ = job.wait()
    assert_true(now_ns() - t0 < 1_500_000_000)
    assert_equal(kept_clip(part), "")
    print("CANCELLED in " + fixed(Float64(now_ns() - t0) / 1e6, 1) + " ms")


def listing(csv: String, folder: String, root: String) raises:
    var sheet = Sheet(read_table(csv).table, False)
    var c = EpisodeColumns(sheet)
    assert_true(c.known())
    var job = list_job(sheet, None, folder, "episodes", root)
    _ = job.wait()
    var r = job.result()
    print("LIST " + r.path + "\nCSV " + r.windows_path + "\nSAID " + r.said + "\nLINE " + r.line)


def bound() raises:
    """What can't be cut, and the command's edges."""
    assert_true(not can_cut("/a/b.mp4") and not can_cut("b.mp4#t=1,2") and not can_cut("/b.mp4#t=5") and not can_cut("ftp://x/b.mp4#t=1,2"))
    assert_true(can_cut("https://x/b.mp4#t=1,2") and not can_cut("/b.mp4#t=0,99999"))
    for bad in ["https://x/b.mp4\r\nX: 1", "https://x/b c.mp4", "https://x/b\t.mp4", "https://x/b\x7f.mp4", "/a\nb.mp4", "/a\x01.mp4"]:
        assert_true(not can_cut(bad + "#t=1,2"), bad)
    assert_true(can_cut("/my data/b.mp4#t=1,2"))  # (a folder on disk may have a space)
    assert_true(clip_path("/b.mp4#t=1,2") != clip_path("/b.mp4#t=1,3"))
    try:
        var c = begin_cut("/nowhere/b.mp4#t=1,2")
        _ = c.finish()
        assert_true(False)
    except e:
        assert_true("No such file" in String(e), String(e))
    assert_equal(delete_command("/d/it's here", [3, 5]), "lerobot-edit-dataset --repo_id 'local/it-s-here' --root '/d/it'\\''s here' --new_repo_id 'local/it-s-here_kept' --new_root '/d/it'\\''s here_kept'"
                 + " --operation.type delete_episodes --operation.episode_indices '[3, 5]'")
    assert_equal(delete_command("/d", []), "")
    assert_equal(delete_command("/d\n; rm", [1]), "")
    assert_equal(delete_command("/d/", [1]), delete_command("/d", [1]))
    assert_equal(delete_config("/d//", [1]), delete_config("/d", [1]))
    for root in ["", "/", "d", "/d\n"]:
        assert_equal(dataset_folder(root), "")
    var many = List[Int]()
    for i in range(30_000):
        many.append(i)
    assert_equal(delete_command("/d", many), "")
    assert_equal(delete_command("/d", many, "/x/l.json"), "lerobot-edit-dataset --config_path '/x/l.json'")
    var hub = hub_home() + "/lab--small/" + "0123456789" * 4  # (opened by its link: named by its Hub name; its folder here holds parts of files)
    assert_equal(delete_command(hub, [3, 5]), "lerobot-edit-dataset --repo_id 'lab/small' --new_repo_id 'local/small_kept' --operation.type delete_episodes --operation.episode_indices '[3, 5]'")
    assert_equal(delete_config(hub, [3]), '{"repo_id": "lab/small", "new_repo_id": "local/small_kept",\n "operation": {"type": "delete_episodes", "episode_indices": [3]}}\n')
    makedirs(clips_dir(), exist_ok=True)
    for i in range(3):
        with open(clips_dir() + "/old" + String(i) + ".mp4", "w") as f:
            f.write("x" * 1000)
        _ = libc.poll(0, 0, 15)
    assert_equal(keep_under(clips_dir(), ".mp4", 2500), 1)
    print("bound: ok")


def hour_old(path: String) raises:
    with open(path, "w") as f:
        f.write("x" * 2000)
    var c = String("touch -d '2 hours ago' '") + path + "'"
    assert_equal(external_call["system", Int32](c.as_c_string_span().ptr()), 0)
    _ = c


def capped(video: String) raises:
    """A clip stops at its cap and nothing of it stays; what an ended process left goes; another cut's file is nobody's to count."""
    makedirs(clips_dir(), exist_ok=True)
    hour_old(clips_dir() + "/left.part")
    hour_old(clips_dir() + "/left.log")
    with open(clips_dir() + "/now.part", "w") as f:  # (another window is cutting)
        f.write("x" * 2000)
    var said = String()
    try:
        var c = begin_cut(video, most=100_000)
        _ = c.finish()
    except e:
        said = String(e)
    assert_true("larger than" in said, said)
    assert_equal(len(listdir(clips_dir())), 1)
    assert_equal(keep_under(clips_dir(), ".mp4", 0), 0)
    var c = begin_cut(video)
    var made = c.finish()
    assert_true(file_exists(made) and file_size(made) > 100_000)
    assert_equal(len(listdir(clips_dir())), 2)
    print("capped: ok")


def open_whole(path: String) raises:
    """A file as a player opens it, its first picture decoded."""
    try:
        var v = VideoSource(path)
        var first = v.next()
        assert_equal(len(first), v.width * v.height)
        print("OPENED", v.width, v.height, v.frames)
    except e:
        print("NOT OPENED", e)


def main() raises:
    var a = argv()
    var mode = String(a[1])
    if mode == "watch":
        watch(String(a[2]), String(a[3]), Int(String(a[4])))
    elif mode == "cancel":
        cancel(String(a[2]))
    elif mode == "list":
        listing(String(a[2]), String(a[3]), String(a[4]))
    elif mode == "capped":
        capped(String(a[2]))
    elif mode == "open":
        open_whole(String(a[2]))
    else:
        bound()

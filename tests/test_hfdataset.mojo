# mojoui.hfdataset, mojoui.rangefetch, mojoui.lerobothub (robotics round 2, L2): a LeRobot dataset opened from a link with only what its
# episodes table needs. Driven by tests/test_hfdataset.py, against a stand-in Hub that counts what it sends (or the real one).
#   scripts/mxbuild.sh tests/test_hfdataset.mojo -o build/l2/test_hfdataset
#   test_hfdataset links | spans | open LINK [OUT] | stop LINK BYTES | watch LINK EPISODE CAMERA | cut PART | greedy HUB FOLDER | stale HUB FOLDER
from std.os.path import isfile
from std.sys import argv
from std.testing import assert_equal, assert_true
from omxcore import JOB_RUNNING, JOB_CANCELLED
from mojoui import libc
from mojoui.charts import fixed
from mojoui.clipcut import begin_cut, can_cut, may_lead
from mojoui.shared import environment
from mojoui.fleetjobs import fleet_job, watch_job, bag_argument_in
from mojoui.hfdataset import dataset_link, hub_file, hub_home, is_hub_link
from mojoui.lerobothub import clip_source, fetch_lerobot
from mojoui.lerobotfleet import read_lerobot
from mojoui.clock import now_ns
from mojoui.rangefetch import RangeStore, Source, Span, joined, missing, inside, megabytes


def refused(text: String, words: String) raises:
    try:
        var l = dataset_link(text)
        raise Error("opened " + l.repo)
    except e:
        assert_true(words in String(e), text + ": " + String(e))


def links() raises:
    for t in ["hf://lerobot/droid_1.0.1", " hf://lerobot/droid_1.0.1/ ", "hf://datasets/lerobot/droid_1.0.1", "https://huggingface.co/datasets/lerobot/droid_1.0.1",
              "https://huggingface.co/datasets/lerobot/droid_1.0.1/tree/main/meta?x=1#y", "http://www.huggingface.co/datasets/lerobot/droid_1.0.1/", "huggingface.co/datasets/lerobot/droid_1.0.1/viewer"]:
        assert_true(is_hub_link(t))
        assert_equal(dataset_link(t).repo, "lerobot/droid_1.0.1")
        assert_equal(dataset_link(t).revision, "")
    assert_equal(dataset_link("hf://a/b@v2.1").revision, "v2.1")
    assert_equal(dataset_link("hf://a/b@refs/pr/3").revision, "refs/pr/3")
    assert_equal(dataset_link("https://huggingface.co/datasets/a/b/tree/v2.1").revision, "v2.1")
    for t in ["/data/droid", "droid", "hf:/a/b", "https://example.com/datasets/a/b", "https://huggingface.co.evil.com/datasets/a/b", "https://evil.com/huggingface.co/datasets/a/b", "", "--help"]:
        assert_true(not is_hub_link(t), t)
    for t in ["hf://droid", "hf://a/b/c", "hf://a/..", "hf://../b", "hf://a/b--c", "hf://a/b c", "hf://a/b;rm", "hf://-a/b", "hf://a/.b", "hf://a/b%2Fc", "hf://", "https://huggingface.co/datasets/squad",
              "hf://a/b\nurl = \"file:///etc/passwd\"", "hf://a/b\"", "hf://user:pw@evil.com/a/b"]:
        refused(t, "isn't a dataset's name")
    for t in ["hf://a/b@../../c", "hf://a/b@x y", "hf://a/b@-x"]:
        refused(t, "isn't a revision")
    refused("https://huggingface.co/lerobot/act_aloha", "isn't a dataset")
    refused("https://huggingface.co/spaces/lerobot/visualize", "isn't a dataset")
    refused("hf://a/b@", "nothing after the @")
    var sha = "0123456789abcdef0123456789abcdef01234567"
    var f = hub_file(hub_home() + "/a--b.c/" + sha + "/videos/x y/f#1.mp4").value().copy()
    assert_equal(f.repo + " " + f.sha + " " + f.name, "a/b.c " + sha + " videos/x y/f#1.mp4")
    assert_true(f.address().endswith("/datasets/a/b.c/resolve/" + sha + "/videos/x%20y/f%231.mp4"), f.address())
    for p in ["/a--b/" + sha + "/../../x", "/a--b/main/x", "/a/" + sha + "/x", "/a--b--c/" + sha + "/x"]:
        assert_true(not hub_file(hub_home() + p), p)
    assert_true(not hub_file("/data/a--b/" + sha + "/x"))
    assert_equal(clip_source("/nowhere/a.mp4#t=1,2"), "")
    assert_true(clip_source(hub_home() + "/a--b/" + sha + "/v/a.mp4#t=1,2").endswith("/" + sha + "/v/a.mp4#t=1,2"))
    assert_true(clip_source(hub_home() + "/a--b/" + sha + "/v/a.mp4").endswith("/v/a.mp4#t=0,1800"))
    if environment("MOJOUI_HF_BASE") == "":  # (the real Hub's addresses are cut, whatever a file is called; the same ones over plain http aren't)
        for name in ["v/a.mp4", "v/a b.mp4", "v/a\tb\r\nc.mp4", "v/é#1?x=2.mp4"]:
            var part = clip_source(hub_home() + "/a--b/" + sha + "/" + name + "#t=1,2")
            assert_true(part == "" or (part.startswith("https://huggingface.co/datasets/a/b/resolve/") and can_cut(part)), part)
        assert_true(can_cut(clip_source(hub_home() + "/a--b/" + sha + "/v/a b.mp4#t=1,2")))
        assert_true(not can_cut("http://huggingface.co/datasets/a/b/resolve/" + sha + "/v/a.mp4#t=1,2") and not can_cut("http://127.0.0.1/a.mp4#t=1,2"))
    assert_equal(bag_argument_in(["omxplorer", "hf://a/b"]), "hf://a/b")
    assert_equal(bag_argument_in(["web.py", "hf://a/b"]), "")
    leads()
    print("links: ok")


def leads() raises:
    """Where an address may send a clip's ffmpeg: its own server; from the Hub, the Hub's others."""
    var hub = String("https://huggingface.co/datasets/a/b/resolve/x/v.mp4")
    for to in ["https://huggingface.co/api/resolve-cache/v", "https://HuggingFace.co/v", "https://us.aws.cdn.hf.co/xet-bridge-us/x?X=1&y=2", "https://cdn-lfs.huggingface.co/x", "https://cas-bridge.xethub.hf.co/x"]:
        assert_true(may_lead(hub, to), to)
    for to in ["http://huggingface.co/v", "http://us.aws.cdn.hf.co/x", "https://evil.com/v", "https://evilhf.co/v", "https://hf.co.evil.com/v", "https://evil.com/.hf.co", "https://evil.com?.hf.co", "https://evil.com#.hf.co",
               "https://evil.com\\.hf.co/v", "https://x.hf.co@evil.com/v", "https://evil.com:443@x.hf.co/v", "https://x.hf.co:8443/v", "https://huggingface.co:8443/v", "https://127.0.0.1/v", "https://[::1]/v",
               "https://169.254.169.254/latest", "https:///v", "https://.hf.co/v", "file:///etc/passwd", "/v", ""]:
        assert_true(not may_lead(hub, to), to)
    assert_true(may_lead("https://x.org/a.mp4", "https://x.org/b.mp4") and not may_lead("https://x.org/a.mp4", "https://cdn.hf.co/b.mp4") and not may_lead("https://x.org/a.mp4", "https://x.org:444/b.mp4"))
    assert_true(not may_lead("https://huggingface.co.evil.com/a.mp4", "https://cdn.hf.co/b.mp4"))


def spans() raises:
    var j = joined([Span(10, 20), Span(0, 5), Span(18, 30), Span(5, 7), Span(3, 3)])
    assert_equal(len(j), 2)
    assert_equal(j[0].hi, 7)
    assert_equal(j[1].hi, 30)
    assert_equal(len(joined([Span(0, 5), Span(9, 12)], 4)), 1)
    var m = missing([Span(0, 100)], [Span(10, 20), Span(50, 120)])
    assert_equal(String(m[0].lo) + "-" + String(m[0].hi) + " " + String(m[1].lo) + "-" + String(m[1].hi) + " " + String(len(m)), "0-10 20-50 2")
    assert_equal(len(missing([Span(12, 18)], [Span(10, 20)])), 0)
    for p in ["", "/a", "a/../b", "a//b", "a/", "./a", "a\\b", "a\nb"]:
        assert_true(not inside(p), p)
    assert_true(inside("meta/episodes/chunk-000/file-000.parquet"))
    assert_equal(megabytes(8_449_000) + " " + megabytes(1_800_000_000_000), "8.4 MB 1800.0 GB")
    # as many as a footer made to be slow can hold, last first: in order at once
    var many = List[Span]()
    for i in range(400_000, 0, -1):
        many.append(Span(i * 100, i * 100 + 50))
    var t0 = now_ns()
    var all = joined(many)
    var none = missing(all, all)
    assert_true(len(all) == 400_000 and all[0].lo == 100 and len(none) == 0 and now_ns() - t0 < 2_000_000_000, "slow: " + String((now_ns() - t0) // 1_000_000) + " ms")
    print("spans: ok")


def _lab(hub: String) -> Source:
    return Source(hub + "/datasets/lab/small/resolve/0123456789abcdef0123456789abcdef01234567/", "", "the Hub")


def greedy(hub: String, folder: String) raises:
    """A fetch in more pieces than anybody needs is refused before a file is made or a server asked."""
    var s = RangeStore(folder)
    s.expect("a/b.bin", 3_000_000_000)
    for i in range(10_000):
        s.want("a/b.bin", i * 200_000, i * 200_000 + 10)
    try:
        s.fetch(_lab(hub))
        raise Error("fetched")
    except e:
        assert_true("pieces" in String(e), String(e))
    assert_true(not isfile(folder + "/a/b.bin") and s.requests == 0)


def stale(hub: String, folder: String) raises:
    """What another window brought, or somebody deleted, since this one looked."""
    var file = String("videos/observation.images.top/chunk-000/file-000.mp4")
    var mine = RangeStore(folder)
    var theirs = RangeStore(folder)
    theirs.expect(file, 50_000)
    mine.expect(file, 50_000)
    theirs.want(file, 0, 100)
    theirs.fetch(_lab(hub))
    mine.want(file, 0, 100)
    mine.fetch(_lab(hub))
    assert_equal(mine.requests, 0)  # (here already: the other window's)
    assert_equal(len(mine.part(file, 0, 100)), 100)
    assert_equal(libc.unlink(folder + "/" + file), 0)
    var again = RangeStore(folder)
    again.expect(file, 50_000)
    again.want(file, 0, 10)
    again.fetch(_lab(hub))
    var last = RangeStore(folder)
    try:
        _ = last.part(file, 50, 100)
        assert_true(False, "a hole read as the file's bytes")
    except e:
        assert_true("aren't here yet" in String(e), String(e))


def open_link(link: String, dest: String) raises:
    var got = fetch_lerobot(link)
    print("FOLDER " + got.folder)
    print("FETCHED " + String(got.bytes) + " " + String(got.requests) + " " + fixed(got.ms, 1))
    var f = read_lerobot(got.folder)
    print("NAME " + f.name())
    print("EPISODES " + String(f.episodes.rows()))
    if dest != "":
        f.write(dest)


def stop(link: String, bytes: Int) raises:
    """The job of a link, cancelled once so many bytes are here."""
    var job = fleet_job(link)
    while job.poll() == JOB_RUNNING and job.progress().done < bytes:
        _ = libc.poll(0, 0, 1)
    job.cancel()
    _ = job.wait()
    print("STOPPED " + String(job.poll() == JOB_CANCELLED) + " at " + String(job.progress().done))


def watch(link: String, episode: Int, camera: String) raises:
    var f = read_lerobot(fetch_lerobot(link).folder)
    var t = f.episodes.copy()
    var row = -1
    for r in range(t.rows()):
        if Int(t.get(t.index("episode"), r)) == episode:
            row = r
    var cell = t.text_of(t.index(camera), Int(t.get(t.index(camera), row)))
    var data = t.text_of(t.index("data_file"), Int(t.get(t.index("data_file"), row)))
    for again in [False, True]:
        var job = watch_job(clip_source(cell), data, episode)
        while job.poll() == JOB_RUNNING:
            _ = libc.poll(0, 0, 2)
        var w = job.result()
        print(("AGAIN " if again else "CLIP ") + w.clip + " " + fixed(w.clip_ms, 1) + " " + w.problem)
        if not again:
            print("SERIES " + String(w.series.rows()) + " " + String(len(w.series.names)) + " " + fixed(w.series_ms, 1) + " " + w.series_problem)
            for k in range(len(w.series.names)):
                var line = "CHANNEL " + w.series.names[k]
                for v in w.series.columns[k]:
                    line += " " + String(v)
                print(line)


def main() raises:
    var a = argv()
    var mode = String(a[1])
    if mode == "links":
        links()
    elif mode == "spans":
        spans()
    elif mode == "open":
        open_link(String(a[2]), String(a[3]) if len(a) > 3 else String(""))
    elif mode == "stop":
        stop(String(a[2]), Int(String(a[3])))
    elif mode == "cut":
        var c = begin_cut(String(a[2]))
        print("CLIP", c.finish())
    elif mode == "greedy":
        greedy(String(a[2]), String(a[3]))
    elif mode == "stale":
        stale(String(a[2]), String(a[3]))
    else:
        watch(String(a[2]), Int(String(a[3])), String(a[4]))

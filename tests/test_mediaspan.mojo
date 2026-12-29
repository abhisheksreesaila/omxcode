# A part of a video as a video of its own (mojoui.mediaspan, mojoui.video): "file.mp4#t=2,5" is 3 seconds long, its frame 0 is
# the file's frame at 2 s, it ends at 5 s, and a second decoder of it (as a player starts one) starts there too. The frames
# are compared with the whole file's own.
#   scripts/mxbuild.sh tests/test_mediaspan.mojo -o build/l1/test_mediaspan && build/l1/test_mediaspan build/l1/tmp
from std.ffi import external_call
from std.os import makedirs
from std.sys import argv
from std.testing import assert_equal, assert_true
from mojoui.mediaspan import media_span, with_span
from mojoui.mediacard import is_video_file
from mojoui.player import Player
from mojoui.video import VideoSource, file_exists


def main() raises:
    var s = media_span("a/file_000.mp4#t=10.866667,21.6")
    assert_equal(s.file, "a/file_000.mp4")
    assert_equal(s.start, 10.866667)
    assert_equal(s.end, 21.6)
    assert_equal(with_span("a/file_000.mp4", 10.866667, 21.6), "a/file_000.mp4#t=10.866667,21.6")
    assert_equal(with_span("a.mp4", 0.0, 1206.0), "a.mp4#t=0,1206")
    assert_equal(with_span("a.mp4", 0.05, 2.000001), "a.mp4#t=0.05,2.000001")
    for odd in ["a.mp4", "a#t=x.mp4", "a.mp4#t=5,2", "a.mp4#t=", "a.mp4#t=1,2,3", "a.mp4#t=-1,2", "a.mp4#t=nan,2", "#t=1,2"]:  # (a file's own name, whole)
        assert_equal(media_span(odd).file, odd)
        assert_true(media_span(odd).whole(), odd)
    assert_true(is_video_file("a/file_000.mp4#t=10.9,21.6"))
    for t in [(0.0, 1e300), (-1.0, 2.0), (3.0, 3.0), (0.0, 1e9)]:  # (times no video has: no part, and never a number that overflowed)
        assert_equal(with_span("a.mp4", t[0], t[1]), "a.mp4")
    print("mediaspan names: ok")

    var tmp = String(argv()[1])
    makedirs(tmp, exist_ok=True)
    var path = tmp + "/ten.mp4"  # (ten seconds, a keyframe only every 250 frames: a part starts between keyframes)
    var cmd = "ffmpeg -v error -y -f lavfi -i testsrc=size=320x180:rate=15:duration=10 -pix_fmt yuv420p '" + path + "'"
    _ = external_call["system", Int32](cmd.as_c_string_span())
    var whole = VideoSource(path)
    assert_equal(whole.frames, 150)
    assert_true(file_exists(path + "#t=2,5"))
    var part = VideoSource(path + "#t=2,5")
    assert_equal(part.frames, 45)
    assert_equal(part.duration, 3.0)
    assert_equal(part.path, path + "#t=2,5")
    assert_equal(part.next(), whole.read(30))
    assert_equal(part.read(44), whole.read(74))
    var px = List[UInt32]()
    assert_true(not part.next_into(px), "a part ends where it says")
    var again = VideoSource(part.info())  # (a player's second decoder: no probe)
    assert_equal(again.frames, 45)
    assert_equal(again.read(10), whole.read(40))
    assert_equal(VideoSource(path + "#t=8,99").frames, 30)  # (past the file's end: to it)
    assert_equal(VideoSource(path + "#t=8").frames, 30)
    var said = String("")
    try:
        _ = VideoSource(path + "#t=20,30")
    except e:
        said = String(e)
    assert_equal(said, "VideoSource: " + path + " ends before 20.0 s")
    # a list of other files named .mp4: as a part (a dataset's cell) it isn't followed
    with open(tmp + "/list.mp4", "w") as f:
        f.write("ffconcat version 1.0\nfile ten.mp4\n")
    var refused = String("")
    try:
        _ = VideoSource(tmp + "/list.mp4#t=0,1")
    except e:
        refused = String(e)
    assert_true("not a video" in refused, "a playlist was read: " + refused)
    print("mediaspan frames: ok")

    var p = Player(path + "#t=2,5")
    assert_true(p.settle())
    assert_equal(p.state.duration, 3.0)
    assert_equal(p.state.time_text(), "0:00 / 0:03")
    assert_equal(p.buf, whole.read(30))
    p.seek(1.0)
    assert_true(p.settle())
    assert_equal(p.buf, whole.read(45))
    print("mediaspan player: ok")

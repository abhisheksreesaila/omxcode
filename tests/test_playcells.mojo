# Goal 78 M3: a column that plays in a card draws its cells as links (mojoui.datagrid.play_kind), and the Links
# error for "=" with an offset says an offset needs "~".
#   scripts/mxbuild.sh tests/test_playcells.mojo -o build/test_playcells && build/test_playcells
# Prints "kind: ok", "tip: ok", "offset: ok", "gutter: ok".
from std.testing import assert_equal, assert_true
from mojoui.datagrid import DataGrid, GridSource, play_kind, play_tip, PLAY_NONE, PLAY_VIDEO, PLAY_AUDIO
from mojoui.links import parse_link, LINK_KEY, LINK_TIME
from mojoui.scene import Scene
from mojoui.text import Font
from themes.omarchy import omarchy_palette


@fieldwise_init
struct Runs(GridSource, Movable):
    """Four runs: episode, clip, sound. Row 0 has a video, row 1 nothing, row 2 only a sound, row 3 a video but is deleted."""

    var unused: Int

    def grid_rows(self) -> Int:
        return 4

    def grid_alive(self, row: Int) -> Bool:
        return row != 3

    def grid_columns(self) -> Int:
        return 3

    def grid_name(self, c: Int) -> String:
        var names: List[String] = ["episode", "clip", "sound"]
        return names[c]

    def grid_numeric(self, c: Int) -> Bool:
        return False

    def grid_editable(self, c: Int) -> Bool:
        return True

    def grid_text(self, c: Int, row: Int) -> String:
        var clips: List[String] = ["clips/F00118.mp4", "", "", "clips/F00121.mp4"]
        var sounds: List[String] = ["", "", "voice/a1.wav", ""]
        return ("F0011" + String(row)) if c == 0 else (clips[row] if c == 1 else sounds[row])

    def grid_type_width(self, c: Int) -> Float64:
        return 100

    def grid_badge(self, c: Int) -> String:
        return "Aa"

    def grid_edited(self, c: Int, row: Int) -> Bool:
        return False


def main() raises:
    assert_equal(play_kind("clips/F00118.mp4", "video"), PLAY_VIDEO)
    assert_equal(play_kind("clips/F00118.MP4", "video"), PLAY_VIDEO)
    assert_equal(play_kind("voice/a1.wav", "video"), PLAY_AUDIO)
    assert_equal(play_kind("take.MP3", "player"), PLAY_AUDIO)
    assert_equal(play_kind("", "video"), PLAY_NONE)  # (an empty cell stays plain)
    assert_equal(play_kind("   ", "video"), PLAY_NONE)
    assert_equal(play_kind("clips/F00118.mp4", ""), PLAY_NONE)  # (a column that plays nowhere: plain text)
    assert_equal(play_kind("droid-paper.pdf", "paper"), PLAY_NONE)  # (a document opens, it doesn't play: every robot run names one)
    print("kind: ok")
    assert_equal(play_tip("clip", "video"), "clip plays in video: click a cell to play it")
    print("tip: ok")
    var said = String("")
    try:
        _ = parse_link("fleet.t = video.t +1.2")
    except e:
        said = String(e)
    assert_true(said.find('an offset needs "~" (a time link)').or_else(-1) >= 0, said)
    assert_true(said.find("fleet.t ~ video.t +1.2").or_else(-1) >= 0, said)
    var named = parse_link("fleet.clip = Robot runs 2024.file")  # (a card whose name ends in a number: a key link, not an offset)
    assert_equal(named.kind, LINK_KEY)
    assert_equal(named.b.card, "Robot runs 2024")
    assert_equal(named.b.column, "file")
    var said2 = String("")
    try:
        _ = parse_link("fleet.t = Robot runs 2024.t -0.5")
    except e:
        said2 = String(e)
    assert_true(said2.find('fleet.t ~ Robot runs 2024.t -0.5').or_else(-1) >= 0, said2)
    var key = parse_link("fleet.clip = video.file")
    assert_equal(key.kind, LINK_KEY)
    var time = parse_link("fleet.t ~ video.t +1.2")
    assert_equal(time.kind, LINK_TIME)
    print("offset: ok")
    var g = DataGrid()
    var runs = Runs(0)
    assert_equal(g.row_plays(0, runs), PLAY_NONE)  # (no link yet: nothing plays)
    g.plays = ["", "video"]  # (fleet.clip = video.file)
    assert_equal(g.row_plays(0, runs), PLAY_VIDEO)
    assert_equal(g.row_plays(1, runs), PLAY_NONE)  # (no clip: no mark)
    assert_equal(g.row_plays(2, runs), PLAY_NONE)
    g.plays = ["", "video", "player"]  # (two playing columns: an empty clip falls through to the sound)
    assert_equal(g.row_plays(0, runs), PLAY_VIDEO)
    assert_equal(g.row_plays(2, runs), PLAY_AUDIO)
    assert_equal(g.row_plays(1, runs), PLAY_NONE)
    var off = DataGrid()
    off.plays = ["", "", "", "video"]  # (names past the last column: ignored)
    assert_equal(off.row_plays(0, runs), PLAY_NONE)
    # drawn: sorted, the deleted row skipped, a mark for each row with a file, in the order shown
    g.set_order([3, 2, 1, 0], 0, True)
    var sc = Scene(500, 220, 2.0)
    g.draw_scene(sc, runs, Font(), omarchy_palette())
    var marked = List[String]()
    for n in sc.notes:
        if n.startswith("gutter "):
            marked.append(n)
    assert_equal(len(marked), 2, " | ".join(marked.copy()))
    assert_equal(marked[0], "gutter 2 play")
    assert_equal(marked[1], "gutter 0 play")
    var none = DataGrid()  # (no link: no marks at all)
    var sc2 = Scene(500, 220, 2.0)
    none.draw_scene(sc2, runs, Font(), omarchy_palette())
    for n in sc2.notes:
        assert_true(not n.startswith("gutter "), n)
    print("gutter: ok")

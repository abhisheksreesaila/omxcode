# mojoui.gtkcss: what a theme's sheet becomes on Ubuntu 24.04's GTK 4.14 and libadwaita 1.5 (D-12635), and that a newer GTK gets it untouched.
#   scripts/mxbuild.sh tests/test_gtkcss.mojo -o build/test_gtkcss && build/test_gtkcss
from std.testing import assert_equal, assert_true
from mojoui.gtkcss import for_this_gtk
from themes.liquid import liquid
from themes.omxqua import omxqua
from themes.skins import skin


def count(text: String, what: String) -> Int:
    return len(text.split(what)) - 1


def last_value(text: String, name: String) -> String:
    """What the last `name…;` in `text` sets: the one GTK keeps."""
    var parts = text.split(name)
    return String(String(parts[len(parts) - 1]).split(";")[0])


def check(name: String, sheet: String) raises:
    """Every chosen-option rule reaches the stand-in, the accent is a named colour, nothing 4.14 can't parse is left."""
    assert_equal(for_this_gtk(sheet, 16, True), sheet, name + ": changed on a GTK that reads it")
    var old = for_this_gtk(sheet, 14, False)
    var chosen = count(sheet, "toggle-group > toggle:checked")
    assert_true(chosen > 0, name + ": the theme marks no chosen option")
    assert_equal(count(old, "box.mui-segments > button.toggle:checked"), chosen, name)
    for what in ["toggle-group", ":root", "--accent-"]:
        assert_equal(count(old, what), 0, name + ": " + what)
    var roots = count(sheet, ":root {")  # (omxqua and liquid lie on the skins' own sheet: two, and the last one counts)
    for colour in ["accent-bg-color", "accent-color", "accent-fg-color"]:
        var named = "@define-color " + colour.replace("-", "_") + " "
        assert_equal(count(old, named), roots, name + ": " + colour)
        assert_equal(last_value(old, named), last_value(sheet, "--" + colour + ": "), name + ": " + colour)
    assert_equal(count(old, "{"), count(old, "}"), name + ": braces")
    assert_equal(count(old, "{"), count(sheet, "{") - roots, name + ": a rule was lost")  # (:root's own)


def main() raises:
    assert_equal(for_this_gtk(":root { --accent-bg-color: #fff; --accent-color: #eee; }\nw { color: red; --accent-fg-color: #000; }\ntoggle-group > toggle:checked { top: 0; }\n", 14, False),
                 "@define-color accent_bg_color #fff;\n@define-color accent_color #eee;\n\nw { color: red;  }\nbox.mui-segments > button.toggle:checked { top: 0; }\n")
    assert_equal(for_this_gtk("a { color: var(--accent-color); }", 14, True), "a { color: @accent_color; }")
    assert_equal(for_this_gtk(":root { --accent-color: #eee; }", 18, False), ":root { --accent-color: #eee; }")  # (variables, and no toggle group)
    for dark in [False, True]:
        var q = omxqua(dark)
        check("omxqua", q.gtk_css)
        check("liquid", liquid(q.palette).gtk_css)
        check("skin", skin("ledger", q.palette).gtk_css)
    print("gtkcss: ok")

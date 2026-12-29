# mojoui.applink: a link a web page may open an app with (robotics round 2, Z1). Whoever wrote the page wrote the link: only one form
# is taken, a dataset on the Hugging Face Hub by name, and nothing is asked of the network or the disk to say no.
#   scripts/mxbuild.sh tests/test_applink.mojo -o build/z1/test_applink && build/z1/test_applink
from std.testing import assert_equal, assert_true
from mojoui.applink import app_link, is_app_link, link_argument_in


def said(text: String) -> String:
    """What the link names, "owner/name" or "owner/name #episode", or "no: " and why."""
    try:
        var l = app_link(text, "omxplorer")
        return l.repo + ((" #" + String(l.episode)) if l.episode >= 0 else String(""))
    except e:
        return "no: " + String(e)


def main() raises:
    assert_equal(said("omxplorer://open?hf=lerobot/droid_1.0.1"), "lerobot/droid_1.0.1")
    assert_equal(said("OMXplorer://open?hf=lerobot/droid_100"), "lerobot/droid_100", "a scheme has no case")
    assert_equal(said("omxplorer://open?hf=a-b/C_d.e&episode=18124"), "a-b/C_d.e #18124")
    assert_equal(said("omxplorer://open?episode=0&hf=a/b"), "a/b #0", "in either order")

    var refused: List[String] = [
        "omxplorer:", "omxplorer://", "omxplorer://open", "omxplorer://open?", "omxplorer://open?hf=", "omxplorer://open?hf", "omxplorer://open?hf=a", "omxplorer://open?hf=/b",
        "omxplorer://open?hf=a/", "omxplorer://open?hf=a/b/", "omxplorer://open?hf=a/b/c", "omxplorer://open?hf=//a/b", "omxplorer://open?hf=../../x", "omxplorer://open?hf=../x",
        "omxplorer://open?hf=a/..", "omxplorer://open?hf=a/.b", "omxplorer://open?hf=a/b--c", "omxplorer://open?hf=-a/b", "omxplorer://open?hf=~/b",
        # another way to say where: a path, a second name, an address, a revision
        "omxplorer://open?path=/etc", "omxplorer://open?hf=a/b&path=/etc", "omxplorer://open?hf=a/b&hf=c/d", "omxplorer://open?hf=a/b&", "omxplorer://open?&hf=a/b",
        "omxplorer://open?hf=a/b&x=1", "omxplorer://open?hf=/etc/passwd", "omxplorer://open?hf=file:///etc", "omxplorer://open?hf=hf://a/b", "omxplorer://open?hf=datasets/a/b",
        "omxplorer://open?hf=huggingface.co/datasets/a/b", "omxplorer://open?hf=https://huggingface.co/datasets/a/b", "omxplorer://open?hf=a/b@main", "omxplorer://open?HF=a/b",
        "omxplorer://open?hf=a/b;hf=c/d", "omxplorer://open?hf=a/b=c",
        # bytes that end or bend something further on
        "omxplorer://open?hf=a/b%0d%0a", "omxplorer://open?hf=a%2Fb", "omxplorer://open?hf=a/b%00", "omxplorer://open?hf=a/b\r\n", "omxplorer://open?hf=a/b\n", "omxplorer://open?hf=a/b ",
        " omxplorer://open?hf=a/b", "omxplorer://open?hf= a/b", "omxplorer://open?hf=a/b\"; id", "omxplorer://open?hf=a/$(id)", "omxplorer://open?hf=a/b#x", "omxplorer://open?hf=a/b?x",
        "omxplorer://open?hf=a/ｂ", "omxplorer://open?hf=a\\b",
        # nearly the address
        "omxplorer:///open?hf=a/b", "omxplorer:////open?hf=a/b", "omxplorer:open?hf=a/b", "omxplorer:/open?hf=a/b", "omxplorer://open/?hf=a/b", "omxplorer://open//?hf=a/b",
        "omxplorer://OPEN?hf=a/b", "omxplorer://run?hf=a/b", "omxplorer://user@open?hf=a/b", "omxplorer://open:80?hf=a/b", "omxplorer://open.evil?hf=a/b",
        # episodes
        "omxplorer://open?hf=a/b&episode=", "omxplorer://open?hf=a/b&episode=-1", "omxplorer://open?hf=a/b&episode=+1", "omxplorer://open?hf=a/b&episode=1.5",
        "omxplorer://open?hf=a/b&episode=0x1", "omxplorer://open?hf=a/b&episode=99999999999999999999", "omxplorer://open?hf=a/b&episode=1&episode=2", "omxplorer://open?episode=1",
        "omxplorer://open?hf=a/b&episode=1 OR 1=1",
        # not this app's
        "javascript:alert(1)", "hf://a/b", "https://huggingface.co/datasets/a/b", "omxplorerx://open?hf=a/b", "xomxplorer://open?hf=a/b", "/etc/passwd", "",
    ]
    for r in refused:
        assert_true(said(r).startswith("no: "), "taken: " + repr(r) + " as " + said(r))
        assert_true(said(r).endswith("omxplorer://open?hf=owner/name"), "says what it takes: " + said(r))
        assert_true("etc" not in said(r) and "alert" not in said(r), "repeats the page's words: " + said(r))
    var long = String("omxplorer://open?hf=a/")
    for _ in range(100_000):
        long += "b"
    assert_true(said(long).startswith("no: "), "100,000 letters")

    # what looks like this app's link is never anything else (a file of that name, a folder), however bad it is
    for w in ["omxplorer://open?path=/etc", "OMXPLORER:x", "omxplorer:/etc/passwd"]:
        assert_true(is_app_link(w, "omxplorer"), w)
    for w in ["/data/omxplorer", "omxplorer", "omxplorer/data", "hf://a/b", "omxplorer.csv", ""]:
        assert_true(not is_app_link(w, "omxplorer"), w)
    assert_equal(link_argument_in(["omxplorer", "omxplorer://open?path=/etc"], "omxplorer"), "omxplorer://open?path=/etc", "refused by who opens it, in words")
    assert_equal(link_argument_in(["omxplorer", "/data", "Omxplorer://open?hf=a/b"], "omxplorer"), "Omxplorer://open?hf=a/b")
    assert_equal(link_argument_in(["omxplorer", "/data/a.csv"], "omxplorer"), "")
    assert_equal(link_argument_in(["omxplorer://open?hf=a/b"], "omxplorer"), "", "the program's own name")
    # a Python host is known by the program's own name; a dataset may be called anything
    for w in ["omxplorer://open?hf=lab/python_demo", "omxplorer://open?hf=python/x", "omxplorer://open?hf=lab/foo.py"]:
        assert_equal(link_argument_in(["/opt/omxplorer", w], "omxplorer"), w)
        assert_equal(link_argument_in(["/env/bin/python3.12", "web.py", w], "omxplorer"), "", "a Python host's words are its own")
        assert_equal(link_argument_in(["mojoui/hosts/web.py", w], "omxplorer"), "")
    print("applink: ok (", len(refused), "refused )")

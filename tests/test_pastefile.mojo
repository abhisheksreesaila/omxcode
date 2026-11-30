# mojoui.pastefile (goal 84, the goal 82 review): a pasted picture's file lives in a private folder (0700, this user's, not
# a symlink), is 0600, and release_paste deletes it and nothing else (a file the person copied in the file manager comes
# through PASTE_FILE too and must never be touched). Run with $TMPDIR / $XDG_RUNTIME_DIR pointing at a scratch folder.
from std.os import getenv, setenv, unsetenv, makedirs
from std.os.path import exists
from std.testing import assert_equal, assert_true, assert_false
from std.ffi import c_int
from mojoui.pastefile import paste_dir, paste_png_path, written_paste, is_paste_file, release_paste, owner_and_mode, private_dir_ok
from mojoui.watch import _c
from mojoui import libc


def _touch(path: String) raises:
    with open(path, "w") as f:
        f.write("not really a png")


def _symlink(target: String, link: String) -> Int:
    var t = target
    var l = link
    var rc = Int(_c[c_int]("symlink", Int(t.as_c_string_span().unsafe_ptr()), Int(l.as_c_string_span().unsafe_ptr())))
    _ = t.byte_length()
    _ = l.byte_length()
    return rc


def main() raises:
    var scratch = getenv("PASTE_TEST_DIR", "")
    assert_true(scratch != "", "PASTE_TEST_DIR names a scratch folder")
    makedirs(scratch, exist_ok=True)
    var uid = owner_and_mode(scratch)[0]
    assert_true(uid >= 0, "the scratch folder can be read")

    # 1. under $XDG_RUNTIME_DIR when it is private
    var run = scratch + "/run"
    makedirs(run, exist_ok=True)
    _ = libc.chmod(run, 0o700)
    _ = setenv("XDG_RUNTIME_DIR", run)
    var dir = paste_dir()
    assert_equal(dir, run + "/mojoui-paste", "the runtime folder's own child")
    var om = owner_and_mode(dir)
    assert_equal(om[0], uid, "owned by this user")
    assert_equal(om[1] & 0o777, 0o700, "mode 0700")
    var p = paste_png_path()
    assert_true(p.startswith(dir + "/paste-") and p.endswith(".png"), "a fresh name inside it: " + p)
    _touch(p)
    _ = libc.chmod(p, 0o644)  # (what the platform's writer leaves, with the usual umask)
    assert_true(written_paste(p), "written_paste finds it")
    assert_equal(owner_and_mode(p)[1] & 0o777, 0o600, "the file is 0600")
    assert_true(is_paste_file(p), "ours")

    # 2. release: ours goes; anything else stays
    var mine = scratch + "/holiday.png"  # (a person's own file, as a file-manager copy hands it over)
    _touch(mine)
    assert_false(is_paste_file(mine), "a person's file isn't ours")
    assert_false(release_paste(mine), "and isn't released")
    assert_true(exists(mine), "it is still there")
    var inside_other = dir + "/holiday.png"  # (in the folder, but not a name we write)
    _touch(inside_other)
    assert_false(release_paste(inside_other), "a name we don't write is left alone, even in the folder")
    assert_true(exists(inside_other), "still there")
    assert_false(is_paste_file(dir + "/../mojoui-paste/paste-1.png"), "no '..'")
    makedirs(dir + "/sub", exist_ok=True)
    assert_false(is_paste_file(dir + "/sub/paste-1.png"), "no deeper folders")
    assert_true(release_paste(p), "ours is released")
    assert_false(exists(p), "and gone")
    assert_false(release_paste(p), "twice is nothing")

    # 3. no runtime folder: $TMPDIR/mojoui-paste-<uid>
    _ = unsetenv("XDG_RUNTIME_DIR")
    var tmp = scratch + "/tmp"
    makedirs(tmp, exist_ok=True)
    _ = setenv("TMPDIR", tmp + "/")
    var d2 = paste_dir()
    assert_equal(d2, tmp + "/mojoui-paste-" + String(uid), "the user's own folder in TMPDIR")
    assert_true(private_dir_ok(d2), "0700, ours")

    # 4. a folder of ours left too open (an old umask): closed to 0700, then used
    var tmp2 = scratch + "/tmp2"
    makedirs(tmp2 + "/mojoui-paste-" + String(uid), exist_ok=True)
    _ = libc.chmod(tmp2 + "/mojoui-paste-" + String(uid), 0o755)
    _ = setenv("TMPDIR", tmp2)
    assert_equal(paste_dir(), tmp2 + "/mojoui-paste-" + String(uid), "used once closed")
    assert_equal(owner_and_mode(tmp2 + "/mojoui-paste-" + String(uid))[1] & 0o777, 0o700, "closed to 0700")

    # 5. someone made the name first as a symlink (to a folder they can read): refused, nothing written
    var tmp3 = scratch + "/tmp3"
    var bait = scratch + "/bait"
    makedirs(tmp3, exist_ok=True)
    makedirs(bait, exist_ok=True)
    _ = libc.chmod(bait, 0o700)
    assert_equal(_symlink(bait, tmp3 + "/mojoui-paste-" + String(uid)), 0, "the symlink was made")
    _ = setenv("TMPDIR", tmp3)
    assert_equal(paste_dir(), "", "a symlink is never the private folder")
    assert_equal(paste_png_path(), "", "so no paste file is named")

    # 6. a runtime folder that isn't private is skipped (TMPDIR's is used)
    var open_run = scratch + "/openrun"
    makedirs(open_run, exist_ok=True)
    _ = libc.chmod(open_run, 0o755)
    _ = setenv("XDG_RUNTIME_DIR", open_run)
    _ = setenv("TMPDIR", tmp)
    assert_equal(paste_dir(), tmp + "/mojoui-paste-" + String(uid), "an open XDG_RUNTIME_DIR isn't trusted")
    print("test_pastefile: all passed")

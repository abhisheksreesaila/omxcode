# mojoui.applespotlight.SpotBook (goal 101 review, D-8957): what Spotlight holds of one document file, reconciled. A first
# start (no book) wipes the domain; a book read back sends only what changed; a note locked or deleted (in another app, or
# while the app was closed) is removed; every locked note is removed again at the first sync of a session; ids carry the
# file's scope; a refused call loses the book (the next plan wipes). Also mojoui.picturetext.media_names. Linux and Mac alike.
#   pixi run mojo run -I . -I vendor tests/test_spotbook.mojo
from std.testing import assert_equal, assert_true, assert_false
from mojoui.applespotlight import SpotBook, SpotLive, SpotPlan
from mojoui.picturetext import media_names
from mojoui import libc
from std.os import getenv, makedirs


def live3(lock_a: Bool = False, drop_b: Bool = False, rev_c: Int = 1) -> List[SpotLive]:
    var out = List[SpotLive]()
    out.append(SpotLive("1", 2 if lock_a else 1, lock_a))
    if not drop_b:
        out.append(SpotLive("2", 1, False))
    out.append(SpotLive("3", rev_c, False))
    out.append(SpotLive("9", 4, True))  # (locked from the start: never indexed)
    return out^


def main() raises:
    var dir = getenv("TMPDIR", "/tmp") + "/test-spotbook-" + String(libc.getpid())
    makedirs(dir, exist_ok=True)
    var path = dir + "/book.txt"
    # a first start: no book → wipe, index every unlocked note, remove the locked one
    var b = SpotBook(path, "777")
    assert_equal(b.domain, "notes-777")
    assert_false(b.known)
    var live = live3()
    var p = b.plan(live, 64)
    assert_true(p.wipe)
    assert_equal(len(p.index), 3)
    assert_equal(p.remove, ["9"])
    b.landed(p, live)
    assert_true(b.plan(live, 64).empty(), "nothing to do right after")
    # the same session: a note changed, then locked and another deleted (another app wrote the file)
    p = b.plan(live3(rev_c=2), 64)
    assert_equal(p.index, ["3"])
    assert_equal(len(p.remove), 0)
    b.landed(p, live3(rev_c=2))
    var after = live3(lock_a=True, drop_b=True, rev_c=2)
    p = b.plan(after, 64)
    assert_false(p.wipe)
    assert_equal(len(p.index), 0)
    assert_true("1" in p.remove and "2" in p.remove, "the locked and the deleted note are removed")
    b.landed(p, after)
    assert_true(b.plan(after, 64).empty())
    # a restart: the book read back; the locked notes are removed once more, nothing else is sent
    var b2 = SpotBook(path, "777")
    assert_true(b2.known)
    p = b2.plan(after, 64)
    assert_false(p.wipe)
    assert_equal(len(p.index), 0)
    assert_equal(len(p.remove), 2)
    assert_true("1" in p.remove and "9" in p.remove, "every locked note removed again in a new session")
    b2.landed(p, after)
    # while closed: a note indexed last time locked, another deleted
    var b3 = SpotBook(path, "777")
    var closed = List[SpotLive]()
    closed.append(SpotLive("1", 2, True))
    closed.append(SpotLive("3", 3, True))  # (locked while the app was closed)
    closed.append(SpotLive("9", 4, True))
    p = b3.plan(closed, 64)
    assert_true("3" in p.remove, "a note locked while the app was closed is removed")
    b3.landed(p, closed)
    var b4 = SpotBook(path, "777")
    assert_equal(len(b4.held), 0, "nothing of it is held any more")
    # the book lost (a refused call, a fresh settings folder): the next plan wipes
    b4.lost()
    assert_false(SpotBook(path, "777").known)
    # batches: at most the limit indexed, the rest marked for later
    var many = List[SpotLive]()
    for i in range(70):
        many.append(SpotLive(String(i), 1, False))
    var b5 = SpotBook("", "5")
    p = b5.plan(many, 64)
    assert_equal(len(p.index), 64)
    assert_true(p.more)
    b5.landed(p, many)
    p = b5.plan(many, 64)
    assert_equal(len(p.index), 6)
    assert_false(p.more)
    # scope: one notes file never takes another's items
    assert_equal(b.item("12"), "777:12")
    assert_equal(b.app_id("777:12"), "12")
    assert_equal(b.app_id("778:12"), "")
    assert_equal(b.app_id("12"), "")
    # a note's pictures, from its own content
    var sha = String("41c4f23bcc46d95ff58501a6750799fd02d15ccdeb7737c4d94770369813d83b")
    var names = media_names('{"nodes":[{"file":"media/' + sha + '.png"},{"file":"media/' + sha + '.png"},{"file":"media/short.png"},{"x":"media/' + sha + '.jpg"}]}')
    assert_equal(names, [sha + ".png", sha + ".jpg"])
    assert_equal(len(media_names("no pictures")), 0)
    _ = libc.unlink(path)
    print("spotbook: first start, changes, lock and delete in and out of a session, restart, lost book, batches, scope, picture names: ok")

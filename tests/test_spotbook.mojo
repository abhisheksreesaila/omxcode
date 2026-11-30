# mojoui.applespotlight.SpotIndex (goal 101 review 2, D-8963; this file tested round 1's SpotBook, which it replaces): what
# Spotlight holds of one document file this session, in memory. Each launch's first sync wipes the domain and indexes every
# unlocked note (whatever happened while closed goes with the wipe); later syncs remove deleted and locked notes and index
# changed ones and those holding a picture whose words came, even one that came while a sync was in flight; a refusal (an
# ERROR at any point) counts nothing and backs off 2 s, 4 s, … 5 min; ids carry the file's scope. Also media_names.
#   pixi run mojo run -I . -I vendor tests/test_spotbook.mojo
from std.testing import assert_equal, assert_true, assert_false
from mojoui.applespotlight import SpotIndex, SpotLive, SpotPlan, take_owner_lock
from mojoui import libc
from std.os import getenv
from mojoui.picturetext import media_names


def notes(lock_a: Bool = False, drop_b: Bool = False, rev_c: Int = 1) -> List[SpotLive]:
    var out = List[SpotLive]()
    out.append(SpotLive("1", 2 if lock_a else 1, lock_a))
    if not drop_b:
        out.append(SpotLive("2", 1, False))
    out.append(SpotLive("3", rev_c, False))
    out.append(SpotLive("9", 4, True))  # (locked from the start: never indexed)
    return out^


def main() raises:
    var ix = SpotIndex("777")
    assert_equal(ix.domain, "notes-777")
    # a launch: wipe and index every unlocked note
    var live = notes()
    var p = ix.plan(live)
    assert_true(p.wipe)
    assert_equal(p.index, ["1", "2", "3"])
    assert_equal(len(p.remove), 0, "the wipe takes everything out")
    ix.sent(p)
    assert_false(ix.may_send(0), "one sync at a time")
    ix.landed(p, ["1", "2", "3"], [1, 1, 1])
    assert_true(ix.plan(live).empty(), "nothing to do right after")
    # a note changed; then one locked (even with its revision held back: refresh's secure check) and one deleted
    p = ix.plan(notes(rev_c=2))
    assert_false(p.wipe)
    assert_equal(p.index, ["3"])
    ix.sent(p)
    ix.landed(p, ["3"], [2])
    var after = notes(lock_a=True, drop_b=True, rev_c=2)
    p = ix.plan(after)
    assert_equal(len(p.index), 0)
    assert_true("1" in p.remove and "2" in p.remove, "the locked and the deleted note are removed")
    # the system refuses (ERROR on one wake, END on the next): nothing counts, a backoff, the removals asked again
    ix.sent(p)
    ix.refused(p, 1_000)
    assert_false(ix.may_send(1_000 + 1_999_999_999), "2 s backoff")
    assert_true(ix.may_send(1_000 + 2_000_000_000))
    var p2 = ix.plan(after)
    assert_true("1" in p2.remove and "2" in p2.remove, "asked again after the refusal")
    ix.sent(p2)
    ix.refused(p2, 10)
    assert_false(ix.may_send(10 + 3_999_999_999), "4 s after the second")
    for _ in range(12):
        ix.sent(p2)
        ix.refused(p2, 10)
    assert_equal(ix.retry_at_ns, 10 + 300_000_000_000, "capped at 5 minutes")
    ix.sent(p2)
    ix.landed(p2, List[String](), List[Int]())
    assert_true(ix.plan(after).empty())
    assert_equal(ix.retry_at_ns, 0, "a landing ends the backoff")
    assert_true(ix.may_send(0))
    # a picture's words: the next sync asks for the notes holding it; one that lands during a sync waits for the next
    ix.picture("aa.png")
    p = ix.plan(after)
    assert_equal(p.pictures, ["aa.png"])
    ix.sent(p)
    ix.picture("bb.png")  # (came while the sync above was in flight)
    ix.landed(p, ["3"], [2])
    var p3 = ix.plan(after)
    assert_equal(p3.pictures, ["bb.png"], "the picture that came during the sync isn't lost")
    ix.sent(p3)
    ix.landed(p3, List[String](), List[Int]())
    assert_true(ix.plan(after).empty())
    # a new launch (a new SpotIndex): wipe again, so notes locked or deleted while closed are gone
    var again = SpotIndex("777")
    var closed = List[SpotLive]()
    closed.append(SpotLive("3", 3, True))
    closed.append(SpotLive("4", 1, False))
    p = again.plan(closed)
    assert_true(p.wipe)
    assert_equal(p.index, ["4"], "only the unlocked note is indexed after the wipe")
    # scope
    assert_equal(ix.item("12"), "777:12")
    assert_equal(ix.app_id("777:12"), "12")
    assert_equal(ix.app_id("778:12"), "")
    assert_equal(ix.app_id("12"), "")
    # a note's pictures, from its own content
    var sha = String("41c4f23bcc46d95ff58501a6750799fd02d15ccdeb7737c4d94770369813d83b")
    var names = media_names('{"nodes":[{"file":"media/' + sha + '.png"},{"file":"media/' + sha + '.png"},{"file":"media/short.png"},{"x":"media/' + sha + '.jpg"}]}')
    assert_equal(names, [sha + ".png", sha + ".jpg"])
    assert_equal(len(media_names("no pictures")), 0)
    # pictures batched while a long scan goes on (review 4, D-8984): a sync every 50 pictures or 10 s, or when the reader is done
    var bx = SpotIndex("5")
    assert_false(bx.pictures_due(0, True), "none waiting")
    for k in range(49):
        bx.picture("p" + String(k) + ".png", 1_000)
    assert_false(bx.pictures_due(2_000, True), "49 while reading: not yet")
    assert_true(bx.pictures_due(2_000, False), "the reader done: due")
    assert_true(bx.pictures_due(1_000 + 10_000_000_000, True), "the oldest 10 s old: due")
    bx.picture("p49.png", 3_000)
    assert_true(bx.pictures_due(3_000, True), "50: due")
    # 1,500 pictures in one plan; a refusal keeps every one for the next (no SQL limit any more: Swift checks a set)
    var many_pics = SpotIndex("6")
    many_pics.started = True
    for k in range(1500):
        many_pics.picture("q" + String(k) + ".png", 0)
    var pp = many_pics.plan(List[SpotLive]())
    assert_equal(len(pp.pictures), 1500)
    many_pics.sent(pp, 5)
    assert_equal(len(many_pics.pictures), 0)
    many_pics.refused(pp, 5)
    assert_equal(len(many_pics.pictures), 1500, "a refusal keeps them all")
    many_pics.retry_at_ns = 0
    var pp2 = many_pics.plan(List[SpotLive]())
    many_pics.sent(pp2, 6)
    many_pics.landed(pp2, List[String](), List[Int]())
    assert_equal(len(many_pics.pictures), 0, "a landing takes them")
    # gone: an id Swift was asked to index but found locked or deleted leaves the held list (review 4, D-8987)
    var gx = SpotIndex("8")
    gx.started = True
    gx.held["4"] = 1
    var gl = List[SpotLive]()
    gl.append(SpotLive("4", 2, False))
    var gp = gx.plan(gl)
    assert_equal(gp.index, ["4"])
    gx.sent(gp, 0)
    gx.landed(gp, List[String](), List[Int](), ["4"])
    assert_true("4" not in gx.held, "taken out by the sync: not held")
    # one process owns a notes file's Spotlight domain (review 3, D-8975): a second taker is refused until the first lets go
    var lock = getenv("TMPDIR", "/tmp") + "/test-spot-owner-" + String(libc.getpid()) + ".lock"
    var a = take_owner_lock(lock)
    assert_true(a >= 0, "the first process takes it")
    assert_equal(take_owner_lock(lock), -1, "a second one is refused")
    _ = libc.close(a)
    var b = take_owner_lock(lock)
    assert_true(b >= 0, "free again once the first let go")
    _ = libc.close(b)
    _ = libc.unlink(lock)
    print("spotindex: launch wipe, changes, lock and delete, refusal and backoff (ended by a landing), pictures during a sync, new launch, scope, picture names, owner lock, picture batching, 1,500 pictures: ok")

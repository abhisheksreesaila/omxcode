# Spotlight's sync never makes the UI thread wait, and never calls a failed read a success (goal 101 review 3, D-8971/D-8972).
# A notes file of 1,500 notes, each referencing a picture whose words are in a PictureText file; omx_spotlight_sync indexes them
# in a Swift Task while this (the "UI thread") keeps writing new pictures' words with PictureText.put, timing each: none may wait
# on a lock the sync holds (round 2's held its picture statement's read lock across the awaits to Core Spotlight, and put's
# COMMIT waited up to 5 s, then dropped the words). Then a query that fails at row 700 must end in ERROR, never a partial FINAL.
# The test's own Spotlight domain is removed at the end.
#   scripts/mac-swift-test tests/test_spotlight_locks.mojo "spotlight"   (MAC_TEST_BUILD=1)
from std.testing import assert_equal, assert_true
from std.sys import CompilationTarget
from std.os import getenv, makedirs
from mojoui.swiftbridge import swift_why, swift_pump, SwiftStream, EV_FINAL, EV_ERROR
from mojoui.applespotlight import spotlight_why, spotlight_sync, spotlight_remove
from mojoui.picturetext import PictureText
from mojoui.sqlite import Database
from mojoui.json import Json, json_string
from mojoui.clock import now_ns
from mojoui import libc
from std.ffi import external_call, c_int


def pic(k: Int) -> String:
    var h = String("")
    var x = UInt64(k * 2654435761 + 12345)
    while h.byte_length() < 64:
        x = x * 6364136223846793005 + 1442695040888963407
        h += String(Int(x >> 60) & 15) if Int(x >> 60) & 15 < 10 else String(chr(87 + (Int(x >> 60) & 15)))
    return h + ".png"


def max_rss_mb() -> Int:
    """The process's peak resident memory (getrusage; bytes on a Mac)."""
    var ru = List[Int](length=18, fill=0)
    _ = external_call["getrusage", c_int](c_int(0), Int(ru.unsafe_ptr()))  # RUSAGE_SELF
    var v = ru[4]
    _ = len(ru)
    return v // (1024 * 1024) if CompilationTarget.is_macos() else v // 1024


def run(req: String, mut cache: PictureText, mut puts: Int, mut worst_ms: Float64, mut failed: Int, start_k: Int) raises -> Tuple[Int, String]:
    """The sync, with put() going on beside it; (kind of its answer, text)."""
    var s = spotlight_sync(req)
    var kind = 0
    var text = String("")
    var t0 = now_ns()
    var k = start_k
    while not s.ended and Float64(now_ns() - t0) / 1e9 < 120:
        for e in s.poll():
            if e.kind == EV_FINAL or e.kind == EV_ERROR:
                kind = e.kind
                text = e.text
        var p0 = now_ns()
        if not cache.put(pic(100000 + k), "words of a picture read while the sync runs " + String(k)):
            failed += 1
        var ms = Float64(now_ns() - p0) / 1e6
        if ms > worst_ms:
            worst_ms = ms
        puts += 1
        k += 1
        _ = swift_pump(1)
    s.free()
    return (kind, text)


def main() raises:
    comptime if not CompilationTarget.is_macos():
        print("spotlight locks: macOS only (" + swift_why() + "): ok")
        return
    var why = spotlight_why()
    if why != "":
        print("spotlight locks: BLOCKED " + why)
        return
    var dir = getenv("TMPDIR", "/tmp") + "/test-spot-locks-" + String(libc.getpid())
    makedirs(dir, exist_ok=True)
    var notes = dir + "/notes.db"
    var db = Database(notes)
    db.exec("PRAGMA journal_mode = WAL")
    db.exec("CREATE TABLE notes (id INTEGER PRIMARY KEY, revision INTEGER, title TEXT, note_type TEXT, secure INTEGER, content TEXT)")
    db.exec("CREATE TABLE note_search (note_id INTEGER, body TEXT)")
    var cache = PictureText(dir + "/pictures.db")
    var filler = String("")
    for i in range(80):
        filler += "word" + String(i) + " "
    db.begin()
    for k in range(1500):
        var md = "Note " + String(k) + " " + filler + " ![](media/" + pic(k) + ")"
        _ = db.run("INSERT INTO notes (id, revision, title, note_type, secure, content) VALUES (?, 1, ?, 'page', 0, ?)",
                   [String(k + 1), "Note " + String(k), '{"version":1,"markdown":' + json_string(md) + "}"])
        _ = db.run("INSERT INTO note_search (note_id, body) VALUES (?, ?)", [String(k + 1), md])
    db.commit()
    for k in range(1500):
        assert_true(cache.put(pic(k), "picturedword" + String(k) + " on a screenshot"), "setup put")
    var domain = "notes-locktest" + String(libc.getpid())
    var scope = "lt" + String(libc.getpid())
    var sql = String("SELECT id, revision, title, 'Page', IFNULL((SELECT body FROM note_search WHERE note_id = notes.id), ''), content FROM notes WHERE secure = 0 AND id > ?1 ORDER BY id LIMIT ?2")
    var req = ('{"domain":' + json_string(domain) + ',"scope":' + json_string(scope) + ',"wipe":true,"all":true,"ids":[],"pictures":[],"remove":[],"db":' + json_string(notes)
               + ',"sql":' + json_string(sql) + ',"pictures_db":' + json_string(dir + "/pictures.db") + ',"max_text":65536,"page":100}')
    var puts = 0
    var worst = 0.0
    var failed = 0
    var t0 = now_ns()
    var indexed = 0
    var syncs = 0
    for n in range(10):  # (a sync takes well under a second here: ten, back to back, put() writing all the while)
        var r = run(req, cache, puts, worst, failed, n * 1000)
        assert_equal(r[0], EV_FINAL, "the sync answered: " + r[1])
        var j = Json.parse(r[1])
        indexed = j.size(j.get(0, "indexed"))
        assert_equal(indexed, 1500)
        syncs += 1
    var secs = Float64(now_ns() - t0) / 1e9
    print("spotlight locks: " + String(syncs) + " syncs of " + String(indexed) + " notes with their pictures' words in " + String(secs) + " s; beside them " + String(puts)
          + " picture words kept by put(), slowest " + String(worst) + " ms, " + String(failed) + " not kept")
    assert_true(puts > 50, "put() ran beside the syncs")
    assert_equal(failed, 0, "no put() dropped its words")
    assert_true(worst < 100, "no put() waited on the sync's lock (slowest " + String(worst) + " ms)")
    # 1,500 new pictures at once (review 4, D-8982): Swift finds the notes holding them in one paged pass (a set, no SQL from names)
    var names = String("")
    for k in range(1500):
        names += ("," if k > 0 else "") + json_string(pic(k))
    var req3 = ('{"domain":' + json_string(domain) + ',"scope":' + json_string(scope) + ',"wipe":false,"all":false,"ids":[],"pictures":[' + names + '],"remove":[],"db":'
                + json_string(notes) + ',"sql":' + json_string(sql) + ',"pictures_db":' + json_string(dir + "/pictures.db") + ',"max_text":65536,"page":100}')
    var r3 = run(req3, cache, puts, worst, failed, 90000)
    assert_equal(r3[0], EV_FINAL, "1,500 pictures: " + r3[1])
    var j3 = Json.parse(r3[1])
    print("spotlight locks: 1,500 new pictures → " + String(j3.size(j3.get(0, "indexed"))) + " notes holding them indexed in one pass")
    assert_equal(j3.size(j3.get(0, "indexed")), 1500)
    # a query that fails at row 700: an ERROR, never a partial FINAL
    var bad = String("SELECT id, revision, title, 'Page', '', CASE WHEN id = 700 THEN abs(-9223372036854775807 - 1) ELSE content END FROM notes WHERE id > ?1 ORDER BY id LIMIT ?2")
    var req2 = ('{"domain":' + json_string(domain) + ',"scope":' + json_string(scope) + ',"wipe":false,"all":true,"ids":[],"pictures":[],"remove":[],"db":' + json_string(notes)
                + ',"sql":' + json_string(bad) + ',"pictures_db":"","max_text":65536,"page":100}')
    var r2 = run(req2, cache, puts, worst, failed, 50000)
    print("spotlight locks: a query failing at row 700 → " + ("ERROR " if r2[0] == EV_ERROR else "kind " + String(r2[0]) + " ") + r2[1])
    assert_equal(r2[0], EV_ERROR, "a failed read is an ERROR")
    # a picture file that can't be opened is an ERROR too (review 4, finding 4)
    var req4 = req3.replace(json_string(dir + "/pictures.db"), json_string(dir + "/no-such-dir/pictures.db"))
    var r4 = run(req4, cache, puts, worst, failed, 95000)
    print("spotlight locks: an unopenable pictures file → " + ("ERROR " if r4[0] == EV_ERROR else "kind " + String(r4[0]) + " ") + r4[1])
    assert_equal(r4[0], EV_ERROR, "a pictures file that can't be opened is an ERROR")
    # a large library (review 4, D-8983): 6,000 notes of 40 KB; pages keep the memory to a page (round 3 held every row)
    var big = dir + "/big.db"
    var bdb = Database(big)
    bdb.exec("PRAGMA journal_mode = WAL")
    bdb.exec("CREATE TABLE notes (id INTEGER PRIMARY KEY, revision INTEGER, title TEXT, note_type TEXT, secure INTEGER, content TEXT)")
    bdb.exec("CREATE TABLE note_search (note_id INTEGER, body TEXT)")
    var chunk = String("")
    while chunk.byte_length() < 40_000:
        chunk += "large library words for the memory test "
    bdb.begin()
    for k in range(6000):
        _ = bdb.run("INSERT INTO notes (id, revision, title, note_type, secure, content) VALUES (?, 1, ?, 'page', 0, '{}')", [String(k + 1), "Big " + String(k)])
        _ = bdb.run("INSERT INTO note_search (note_id, body) VALUES (?, ?)", [String(k + 1), chunk + String(k)])
    bdb.commit()
    var rss0 = max_rss_mb()
    var req5 = ('{"domain":' + json_string(domain) + ',"scope":' + json_string(scope + "b") + ',"wipe":false,"all":true,"ids":[],"pictures":[],"remove":[],"db":' + json_string(big)
                + ',"sql":' + json_string(sql) + ',"pictures_db":"","max_text":65536,"page":100}')
    var t5 = now_ns()
    var r5 = run(req5, cache, puts, worst, failed, 99000)
    var rss1 = max_rss_mb()
    assert_equal(r5[0], EV_FINAL, "the large library: " + r5[1])
    var j5 = Json.parse(r5[1])
    print("spotlight locks: a 6,000-note library (~240 MB of words) indexed in " + String(Float64(now_ns() - t5) / 1e9) + " s; peak memory "
          + String(rss0) + " → " + String(rss1) + " MB (+" + String(rss1 - rss0) + ")")
    assert_equal(j5.size(j5.get(0, "indexed")), 6000)
    assert_true(rss1 - rss0 < 120, "the sync's memory stays near a page, not the library")
    var clean = spotlight_remove(List[String](), domain)
    var t1 = now_ns()
    while not clean.ended and Float64(now_ns() - t1) / 1e9 < 30:
        _ = clean.poll()
        _ = swift_pump(5)
    clean.free()
    print("spotlight locks: ok")

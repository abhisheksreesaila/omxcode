# mojoui.picturetext (goal 101): the words found in an app's pictures, kept in a small SQLite file of the app's own (an FTS5
# index), so a search finds a screenshot by what it says. Words are read on the Mac by mojoui.applevision (Apple's Vision),
# one picture at a time, in the background (PictureReader); a picture is read once (the file's name is its content hash in
# apps that store pictures by hash, so a name is enough to know it). Never written into the app's own documents.
#
#   var cache = PictureText(config_dir("app") + "/picture-text.db")
#   var reader = PictureReader()
#   reader.want(cache, "/notes/media/ab12….png", "ab12….png")       # queued unless already read
#   reader.step(cache)            # from update() on App.jobs_message (Swift wakes the host as each picture is done): True when one landed
#   cache.find("invoice 2024")    # [PicHit(name, snippet)] best first
# Linux: PictureReader says why (vision_why) and reads nothing; PictureText still keeps and finds what is in it.

from mojoui.sqlite import Database, fts_prefix_query
from std.collections import Dict
from mojoui.applevision import vision_why, picture_text
from mojoui.swiftbridge import SwiftStream, EV_FINAL, EV_ERROR
from mojoui.clock import wall_seconds, now_ns


@fieldwise_init
struct PicHit(Copyable, Movable):
    var name: String  # the picture's name as the app stores it
    var snippet: String  # words around the match


struct PictureText(Movable):
    var db: List[Database]  # empty: no cache (why says)
    var why: String
    var path: String  # the file (another reader, e.g. a Spotlight sync in Swift, opens it read-only)

    def __init__(out self, path: String):
        self.db = List[Database]()
        self.why = ""
        self.path = path
        try:
            var d = Database(path, busy_ms=200)  # (goal 101 review 3, D-8971: the UI thread writes here; it never waits long)
            d.exec("PRAGMA journal_mode = WAL")  # (readers, e.g. a Spotlight sync in Swift, never block this writer, nor it them)
            d.exec("CREATE VIRTUAL TABLE IF NOT EXISTS picture_words USING fts5(name UNINDEXED, words, tokenize = 'unicode61 remove_diacritics 2')")
            d.exec("CREATE TABLE IF NOT EXISTS pictures_read (name TEXT PRIMARY KEY, words INTEGER NOT NULL, at REAL NOT NULL)")
            # (goal 101 review 2, D-8964) the words by name in a plain table with a key: a lookup is an index probe, not a scan of an
            # FTS5 column marked UNINDEXED; filled from the FTS table once for files written before it
            d.exec("CREATE TABLE IF NOT EXISTS picture_text (name TEXT PRIMARY KEY, words TEXT NOT NULL)")
            d.exec("INSERT OR IGNORE INTO picture_text (name, words) SELECT name, words FROM picture_words")
            self.db.append(d^)
        except e:
            self.why = "the picture words file couldn't open: " + String(e)

    def known(self, name: String) -> Bool:
        """The picture was read already (words or none)."""
        if len(self.db) == 0:
            return True
        try:
            var q = self.db[0].prepare("SELECT 1 FROM pictures_read WHERE name = ?")
            q.bind(1, name)
            return q.step()
        except:
            return True

    def put(mut self, name: String, words: String) -> Bool:
        """What picture `name` says ("" nothing), replacing what was kept; False when it couldn't be written (the reader tries
        that picture again later, D-8971)."""
        if len(self.db) == 0:
            return False
        try:
            self.db[0].begin()
            _ = self.db[0].run("DELETE FROM picture_words WHERE name = ?", [name])
            _ = self.db[0].run("DELETE FROM picture_text WHERE name = ?", [name])
            if String(words.strip()) != "":
                _ = self.db[0].run("INSERT INTO picture_words (name, words) VALUES (?, ?)", [name, words])
                _ = self.db[0].run("INSERT INTO picture_text (name, words) VALUES (?, ?)", [name, words])
            _ = self.db[0].run("INSERT OR REPLACE INTO pictures_read (name, words, at) VALUES (?, ?, ?)", [name, String(words.byte_length()), String(wall_seconds())])
            self.db[0].commit()
            return True
        except e:
            _ = self.db[0].rollback_quiet()
            print("PICTURE TEXT: " + name + " not kept (" + String(e) + "): read again later", flush=True)
            return False

    def known_names(self) -> Dict[String, Int]:
        """Every picture read already, in one query (review 4, D-8989: a scan of thousands asks once, not once a picture)."""
        var out = Dict[String, Int]()
        if len(self.db) == 0:
            return out^
        try:
            var q = self.db[0].prepare("SELECT name FROM pictures_read")
            while q.step():
                out[q.text(0)] = 1
        except:
            pass
        return out^

    def words_of(self, name: String) -> String:
        if len(self.db) == 0:
            return ""
        try:
            var q = self.db[0].prepare("SELECT words FROM picture_text WHERE name = ?")
            q.bind(1, name)
            return q.text(0) if q.step() else String("")
        except:
            return ""

    def count(self) -> Int:
        """Pictures read so far."""
        if len(self.db) == 0:
            return 0
        try:
            return self.db[0].count("SELECT COUNT(*) FROM pictures_read")
        except:
            return 0

    def find(self, query: String, limit: Int = 30) -> List[PicHit]:
        """Pictures whose words hold every typed word (as prefixes), best first."""
        var out = List[PicHit]()
        var m = fts_prefix_query(query)
        if len(self.db) == 0 or m == "":
            return out^
        try:
            var q = self.db[0].prepare("SELECT name, snippet(picture_words, 1, '', '', ' … ', 12) FROM picture_words WHERE picture_words MATCH ? ORDER BY bm25(picture_words) LIMIT " + String(limit))
            q.bind(1, m)
            while q.step():
                out.append(PicHit(q.text(0), " ".join(q.text(1).split())))
        except:
            pass
        return out^


struct PictureReader(Movable):
    """Pictures waiting to be read, one at a time on Vision's own thread."""
    var paths: List[String]
    var names: List[String]
    var now: SwiftStream
    var now_name: String
    var now_path: String
    var later_names: List[String]  # pictures read but not kept (the file was busy): read again once the rest are done
    var later_paths: List[String]
    var retried: List[String]
    var got: Bool  # the picture being read has its answer (FINAL or ERROR came)
    var started_ns: Int  # when it was started
    var read: Int  # pictures read since start
    var why: String  # "" when Vision runs here

    def __init__(out self):
        self.paths = List[String]()
        self.names = List[String]()
        self.now = SwiftStream(0)
        self.now_name = ""
        self.now_path = ""
        self.later_names = List[String]()
        self.later_paths = List[String]()
        self.retried = List[String]()
        self.got = False
        self.started_ns = 0
        self.read = 0
        self.why = vision_why()

    def want(mut self, cache: PictureText, path: String, name: String):
        if len(cache.db) == 0:  # (review 5, D-8995: nowhere to keep the words: read nothing)
            self.why = "the pictures' words can't be kept: " + cache.why
            return
        if self.why != "" or cache.known(name) or name in self.names or name == self.now_name:
            return
        self.paths.append(path)
        self.names.append(name)

    def want_many(mut self, cache: PictureText, paths: List[String], names: List[String]):
        """want() for a whole folder: the read ones known from one query."""
        if len(cache.db) == 0:  # (review 5, D-8995: nowhere to keep the words: read nothing, and say why)
            self.why = "the pictures' words can't be kept: " + cache.why
            print("PICTURE TEXT: " + self.why, flush=True)
            return
        if self.why != "":
            return
        var known = cache.known_names()
        var queued = Dict[String, Int]()
        for n in self.names:
            queued[n] = 1
        for k in range(len(names)):
            if names[k] not in known and names[k] not in queued and names[k] != self.now_name:
                self.paths.append(paths[k])
                self.names.append(names[k])
                queued[names[k]] = 1

    def busy(self) -> Bool:
        return self.now_name != "" or len(self.names) > 0 or len(self.later_names) > 0

    def step(mut self, mut cache: PictureText) -> Bool:
        """The picture being read, if done, kept; the next one started. True when one landed."""
        if self.why != "":
            return False
        var landed = False
        if self.now_name != "":
            for e in self.now.poll():
                if e.kind == EV_FINAL:
                    if not cache.put(self.now_name, e.text) and self.now_name not in self.retried:  # (once more per session)
                        self.retried.append(self.now_name)
                        self.later_paths.append(self.now_path)
                        self.later_names.append(self.now_name)
                    print("PICTURE TEXT: " + self.now_name + " " + String(e.text.byte_length()) + " bytes in " + String((now_ns() - self.started_ns) // 1_000_000) + " ms", flush=True)
                    landed = True
                    self.got = True
                elif e.kind == EV_ERROR:
                    _ = cache.put(self.now_name, "")  # (unreadable: not tried again each start)
                    print("PICTURE TEXT: " + self.now_name + " unreadable: " + e.text, flush=True)
                    landed = True
                    self.got = True
            if self.now.ended:
                self.now.free()
                self.now = SwiftStream(0)
                if not self.got:
                    _ = cache.put(self.now_name, "")
                self.now_name = ""
                self.got = False
                self.read += 1
        if self.now_name == "" and len(self.names) == 0 and len(self.later_names) > 0:  # (pictures whose words couldn't be kept: once more, after the rest)
            self.names = self.later_names^
            self.paths = self.later_paths^
            self.later_names = List[String]()
            self.later_paths = List[String]()
        if self.now_name == "" and len(self.names) > 0:
            self.now_name = self.names.pop(0)
            self.now_path = self.paths.pop(0)
            self.now = picture_text(self.now_path)
            self.started_ns = now_ns()
        return landed


def media_names(content: String) -> List[String]:
    """The picture names a document holds ("media/<sha256>.<ext>" → "<sha256>.<ext>", each once, as apps that store pictures
    by hash write them): what its pictures are, read from the document itself (goal 101, D-8960: never a scan of every picture)."""
    var out = List[String]()
    var at = content.find("media/").or_else(-1)
    var b = content.as_bytes()
    while at >= 0:
        var k = at + 6
        var start = k
        while k < len(b) and k - start < 80 and ((b[k] >= 48 and b[k] <= 57) or (b[k] >= 97 and b[k] <= 122) or (b[k] >= 65 and b[k] <= 90) or b[k] == 46):
            k += 1
        if k - start > 64:
            var name = String(content[byte=start:k])
            if name not in out:
                out.append(name)
        at = content.find("media/", k).or_else(-1)
    return out^

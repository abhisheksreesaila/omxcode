# mojoui.agentthreads: an agent chat's threads kept in SQLite (goal 106 M4, D-10632..): one file in the app's data folder,
# a row per thread holding what it takes to show the thread again after the app restarts: its messages (as a RunAgentInput
# carries them), the shared state, and its A2UI surfaces (render_ui's screens come back from the messages themselves:
# mojoui.agentui's Screens.restore). Any app can use the store; mojoui.agentchat's AgentChat.keep_threads() uses it in one line.
#
#   var store = ThreadStore(threads_file("myapp"))     # created if missing; a file that isn't a database is moved aside
#   store.list()                                       # [ThreadInfo(id, title, updated, count)], newest first
#   store.load(id)                                     # Optional[SavedThread]
#   save_thread(store.path, t)                         # what ThreadSaveJob runs off the UI thread (its own connection)
#
# Bounded: a thread keeps its newest messages up to MAX_THREAD_BYTES, its state up to MAX_STATE_BYTES and its surfaces up to
# MAX_SURFACE_BYTES; the store keeps the MAX_THREADS most recently updated threads. Writes go through jobs (ThreadSaveJob,
# ThreadOpJob) on their own connections, never on the UI thread; a save carries a sequence number and lands only when it is
# newer than the row's, and a deleted thread's id is remembered (`gone`) so a save still under way never brings it back.
# The schema is versioned with PRAGMA user_version (THREADS_SCHEMA): a file from a newer version is left as it is and the
# store is off (problem says why).

from omxcore import JobBody, JobCtl
from mojoui.sqlite import Database
from mojoui.files import data_dir, file_exists
from mojoui.shared import make_dir
from mojoui.clock import wall_seconds
from mojoui.libc import rename

comptime THREADS_SCHEMA = 1  # PRAGMA user_version this module writes and reads
comptime MAX_THREAD_BYTES = 2 * 1024 * 1024  # a thread's stored messages: the newest that fit
comptime MAX_STATE_BYTES = 1024 * 1024  # a thread's stored shared state (bigger: not kept, the thread reopens with {})
comptime MAX_SURFACE_BYTES = 1024 * 1024  # a thread's stored A2UI surfaces (bigger: not kept)
comptime MAX_THREADS = 500  # threads the file keeps (the least recently updated go first)
comptime MAX_LISTED = 200  # threads list() reads
comptime MAX_TITLE = 60  # bytes of the first user message a thread is called by
comptime THREADS_FILE = "agent-threads.db"
comptime UI_BUSY_MS = 250  # the UI thread's connection waits this long for a writer (it only reads; WAL readers never wait)
comptime JOB_BUSY_MS = 10_000  # a save's connection waits this long for another save

comptime OP_DELETE = 1
comptime OP_RENAME = 2

comptime _SCHEMA = (
    "CREATE TABLE IF NOT EXISTS threads(id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', named INTEGER NOT NULL DEFAULT 0,"
    + " created INTEGER NOT NULL, updated INTEGER NOT NULL, seq INTEGER NOT NULL, runs INTEGER NOT NULL DEFAULT 0,"
    + " count INTEGER NOT NULL DEFAULT 0, messages TEXT NOT NULL, state TEXT NOT NULL, surfaces TEXT NOT NULL);"
    + " CREATE INDEX IF NOT EXISTS threads_updated ON threads(updated);"
    + " CREATE TABLE IF NOT EXISTS gone(id TEXT PRIMARY KEY, at INTEGER NOT NULL);"
)


def threads_file(app: String) -> String:
    """Where an app's agent threads live: <data_dir(app)>/agent-threads.db ($OMX_DATA moves it, as for every data file)."""
    return data_dir(app) + "/" + THREADS_FILE


def wall_ms() -> Int:
    return Int(wall_seconds() * 1000.0)


def title_of(first_user: String) -> String:
    """A thread's name: its first user message on one line, at most MAX_TITLE bytes (cut at a character), "New chat" when empty."""
    var flat = String(first_user.replace("\n", " ").strip())
    if flat.byte_length() == 0:
        return "New chat"
    if flat.byte_length() <= MAX_TITLE:
        return flat^
    var b = flat.as_bytes()
    var end = MAX_TITLE
    while end > 0 and b[end] >= 128 and b[end] < 192:
        end -= 1
    return String(flat[byte=:end]) + "…"


@fieldwise_init
struct ThreadInfo(Copyable, Movable):
    """A thread as the list shows it."""

    var id: String
    var title: String
    var updated: Int  # unix ms of its last save
    var count: Int  # messages kept


struct SavedThread(Copyable, Movable):
    """What a thread's row holds: enough to show it again."""

    var id: String
    var title: String
    var messages: String  # JSON list, as a RunAgentInput's "messages" (mojoui.agui: Agent.saved_messages)
    var state: String  # JSON (the shared state)
    var surfaces: String  # JSON (mojoui.a2ui: A2ui.snapshot), "" none
    var runs: Int  # runs made on it (run ids go on from here)
    var seq: Int  # the save's sequence number: a row takes only a newer one
    var count: Int  # messages in `messages`
    var updated: Int  # unix ms when the save was made (on the UI thread: the list's order is when the person spoke, not when a job ran)
    var named: Bool  # `title` is a name the person gave (rename): it lands with the save even when the rename's own write
    #                  came first, on a row that wasn't there yet (review round 1)

    def __init__(out self, id: String, title: String, messages: String, state: String, surfaces: String, runs: Int, seq: Int,
                 count: Int, updated: Int, named: Bool = False):
        self.id = id
        self.title = title
        self.messages = messages
        self.state = state
        self.surfaces = surfaces
        self.runs = runs
        self.seq = seq
        self.count = count
        self.updated = updated
        self.named = named


def _open(path: String, busy_ms: Int) raises -> Database:
    var db = Database(path, busy_ms=busy_ms)
    db.exec("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL")
    return db^


def _version(db: Database) raises -> Int:
    return db.count("PRAGMA user_version")


def _ready(db: Database) raises -> String:
    """Makes the tables on a fresh file; "" when the file is ours to use, else why not (a newer version's)."""
    var v = _version(db)
    if v > THREADS_SCHEMA:
        return "the threads file was written by a newer version (schema " + String(v) + "): left as it is, threads not kept"
    if v < THREADS_SCHEMA:  # (0: a new file, or one with none of our tables. Later versions migrate from here.)
        db.begin()
        try:
            db.exec(_SCHEMA)
            db.exec("PRAGMA user_version = " + String(THREADS_SCHEMA))
            db.commit()
        except e:
            _ = db.rollback_quiet()
            raise e^
    _ = db.count("SELECT count(*) FROM threads")  # (a file whose pages are damaged fails here, not later)
    return ""


def damaged(why: String) -> Bool:
    """Whether an open or first read failed because the file itself is unusable (SQLITE_NOTADB "file is not a database",
    SQLITE_CORRUPT "database disk image is malformed", or a file claiming our schema without its table), not because it
    was busy (another app instance writing: "database is locked"), unreadable for now (I/O, permissions, a full disk) or
    out of memory: only a damaged file may be moved aside (review round 1)."""
    return why.find("file is not a database").or_else(-1) >= 0 or why.find("malformed").or_else(-1) >= 0 or why.find("no such table").or_else(-1) >= 0


struct ThreadStore(Movable):
    """The threads file, read on the UI thread (list, load); written by jobs (save_thread, thread_op)."""

    var path: String
    var db: Optional[Database]  # the UI thread's connection (None: the store is off)
    var problem: String  # why the store is off, or what happened to a damaged file ("" fine)

    def __init__(out self):
        """No store: threads live only while the app runs."""
        self.path = ""
        self.db = None
        self.problem = "threads aren't kept"

    def __init__(out self, path: String):
        """Opens (or makes) the file at `path` and its folder. Never raises: a file that isn't a threads database (damaged())
        is moved aside to <path>.damaged-<ms> and a fresh one made; any other failure (busy, locked, I/O) leaves the file
        as it is and turns the store off; when that or the fresh file fails, `problem` says why."""
        self.path = path
        self.db = None
        self.problem = ""
        var slash = path.rfind("/").or_else(-1)
        if slash > 0:
            make_dir(String(path[byte=:slash]))
        try:
            var db = _open(path, UI_BUSY_MS)
            var why = _ready(db)
            if why != "":
                self.problem = why
                return
            self.db = db^
            return
        except e:
            var why = String(e)
            self.problem = "the threads file couldn't be read (" + why + ")"
            if not damaged(why):  # (a second instance holding it, a disk error: the file is fine, only not ours now)
                self.problem += ": left as it is, threads not kept"
                return
        if not file_exists(path):
            return  # (nothing to move aside: the folder can't be written)
        var aside = path + ".damaged-" + String(wall_ms())
        if rename(path, aside) != 0:
            self.problem += "; it couldn't be moved aside: threads not kept"
            return
        for suffix in ["-wal", "-shm"]:
            if file_exists(path + suffix):
                _ = rename(path + suffix, aside + suffix)
        try:
            var db = _open(path, UI_BUSY_MS)
            var why = _ready(db)
            if why != "":
                self.problem = why
                return
            self.db = db^
            self.problem += "; moved aside to " + aside + ", a new one started"
        except e:
            self.problem += "; a new one couldn't be made (" + String(e) + "): threads not kept"

    def ok(self) -> Bool:
        return Bool(self.db)

    def list(self, most: Int = MAX_LISTED) -> List[ThreadInfo]:
        """The threads, most recently updated first (at most `most`; nothing when the store is off or the read fails)."""
        var out = List[ThreadInfo]()
        if not self.db:
            return out^
        try:
            var q = self.db.value().prepare("SELECT id, title, updated, count FROM threads ORDER BY updated DESC, rowid DESC LIMIT ?")
            q.bind(1, most)
            while q.step():
                out.append(ThreadInfo(q.text(0), q.text(1), q.int(2), q.int(3)))
        except:
            pass
        return out^

    def load(self, id: String) -> Optional[SavedThread]:
        """The thread's row, or None (not there, the store off, or the read failed)."""
        if not self.db:
            return None
        try:
            var q = self.db.value().prepare("SELECT id, title, messages, state, surfaces, runs, seq, count, updated, named FROM threads WHERE id = ?")
            q.bind(1, id)
            if q.step():
                return SavedThread(q.text(0), q.text(1), q.text(2), q.text(3), q.text(4), q.int(5), q.int(6), q.int(7), q.int(8), q.int(9) != 0)
        except:
            pass
        return None

    def has(self, id: String) -> Bool:
        if not self.db:
            return False
        try:
            return self.db.value().one_text("SELECT id FROM threads WHERE id = ?", [id]) == id
        except:
            return False


def save_thread(path: String, t: SavedThread, busy_ms: Int = JOB_BUSY_MS) raises:
    """Writes a thread's row (on whatever thread calls it, with its own connection): inserted, or updated when `t.seq` is
    newer than the row's; never for a deleted id. The title: the save's when it is a given name (`t.named`), else a name
    the row was given (rename) stays, else the save's. Then only the MAX_THREADS most recently updated threads are kept."""
    var db = _open(path, busy_ms)
    var why = _ready(db)
    if why != "":
        raise Error(why)
    var now = t.updated if t.updated > 0 else wall_ms()
    db.begin()
    try:
        var q = db.prepare(
            "INSERT INTO threads(id, title, named, created, updated, seq, runs, count, messages, state, surfaces)"
            + " SELECT ?1, ?2, ?10, ?3, ?3, ?4, ?5, ?6, ?7, ?8, ?9 WHERE NOT EXISTS (SELECT 1 FROM gone WHERE id = ?1)"
            + " ON CONFLICT(id) DO UPDATE SET title = CASE WHEN excluded.named = 1 THEN excluded.title"
            + " WHEN threads.named = 1 THEN threads.title ELSE excluded.title END, named = max(threads.named, excluded.named),"
            + " updated = excluded.updated, seq = excluded.seq, runs = excluded.runs, count = excluded.count,"
            + " messages = excluded.messages, state = excluded.state, surfaces = excluded.surfaces WHERE excluded.seq > threads.seq")
        q.bind(1, t.id)
        q.bind(2, t.title)
        q.bind(3, now)
        q.bind(4, t.seq)
        q.bind(5, t.runs)
        q.bind(6, t.count)
        q.bind(7, t.messages)
        q.bind(8, t.state)
        q.bind(9, t.surfaces)
        q.bind(10, 1 if t.named else 0)
        q.run()
        var old = db.prepare("DELETE FROM threads WHERE id IN (SELECT id FROM threads ORDER BY updated DESC, rowid DESC LIMIT -1 OFFSET ?)")
        old.bind(1, MAX_THREADS)
        old.run()
        db.commit()
    except e:
        _ = db.rollback_quiet()
        raise e^


def thread_op(path: String, op: Int, id: String, title: String = "", busy_ms: Int = JOB_BUSY_MS) raises:
    """OP_DELETE: the thread's row goes and its id is remembered (a save still under way can't bring it back);
    OP_RENAME: the thread is called `title` from now on (saves keep it)."""
    var db = _open(path, busy_ms)
    var why = _ready(db)
    if why != "":
        raise Error(why)
    db.begin()
    try:
        if op == OP_DELETE:
            _ = db.run("DELETE FROM threads WHERE id = ?", [id])
            var g = db.prepare("INSERT OR REPLACE INTO gone(id, at) VALUES (?, ?)")
            g.bind(1, id)
            g.bind(2, wall_ms())
            g.run()
            _ = db.run("DELETE FROM gone WHERE id IN (SELECT id FROM gone ORDER BY at DESC LIMIT -1 OFFSET 5000)")
        elif op == OP_RENAME:
            _ = db.run("UPDATE threads SET title = ?, named = 1 WHERE id = ?", [title, id])
        db.commit()
    except e:
        _ = db.rollback_quiet()
        raise e^


struct ThreadSaveJob(JobBody):
    """save_thread off the UI thread: "" when written, else why not."""

    comptime Out = String
    var path: String
    var thread: SavedThread

    def __init__(out self, path: String, var thread: SavedThread):
        self.path = path
        self.thread = thread^

    def run(mut self, ctl: JobCtl) raises -> String:
        try:
            save_thread(self.path, self.thread)
            return ""
        except e:
            return String(e)


struct ThreadOpJob(JobBody):
    """thread_op off the UI thread: "" when done, else why not."""

    comptime Out = String
    var path: String
    var op: Int
    var id: String
    var title: String

    def __init__(out self, path: String, op: Int, id: String, title: String = ""):
        self.path = path
        self.op = op
        self.id = id
        self.title = title

    def run(mut self, ctl: JobCtl) raises -> String:
        try:
            thread_op(self.path, self.op, self.id, self.title)
            return ""
        except e:
            return String(e)

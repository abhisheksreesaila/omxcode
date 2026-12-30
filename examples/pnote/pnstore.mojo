# Personal Note's notes file (goal 79): its schema, made when the app starts with none (Personal Note's own app_schema.py and the
# columns it adds, so the web app opens the file as its own), and the changes to whole notes as its API makes them
# (services.py create_note, move_note, delete_note): the row, the search index and the change log in one transaction.

from mojoui.sqlite import Database
from mojoui.docstore import RowNew, RowSave, Followup, SqlArg, NewResult, SaveResult, NEW_ROW, text_arg, int_arg, new_row, drop_row, save_row, row_revision
from mojoui.crypto import random_bytes
from mojoui.files import private_dir, data_dir
from mojoui.json import Json, json_string, J_STRING
from mojoui.jsonedit import Change, patched
from mojoui.agentedit import changed_span
from mojoui.clock import wall_seconds

comptime EMPTY_CANVAS = '{"nodes":[],"edges":[],"pn":{"schemaVersion":1,"page":{"columns":1,"rows":1},"grid":{"width":860,"height":1080}}}'
comptime EMPTY_PAGE = '{"version":1,"markdown":"","ink":{"marks":[],"drawings":[]}}'
comptime EMPTY_MAP = '{"version":1,"title":"Untitled mind map","rootId":"root","defaultPresentation":"box","nodes":[{"id":"root","parentId":null,"text":"Central idea","x":0,"y":0,"color":"#ef684b","fontSize":28,"bold":true,"font":"hand","presentation":"box","curve":78}]}'

comptime SCHEMA = """
CREATE TABLE IF NOT EXISTS notes (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
    resource_id TEXT,
    revision INTEGER NOT NULL DEFAULT 1,
    note_type TEXT NOT NULL DEFAULT 'canvas',
    content_format TEXT NOT NULL DEFAULT 'fabric',
  title TEXT NOT NULL DEFAULT 'Untitled note',
  content TEXT NOT NULL DEFAULT '{"objects":[]}',
  page_state TEXT NOT NULL DEFAULT '{"columns":1,"rows":1}',
  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE IF NOT EXISTS notebooks (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
    resource_id TEXT,
    revision INTEGER NOT NULL DEFAULT 1,
  name TEXT NOT NULL,
  color TEXT NOT NULL DEFAULT '#B86B4B',
  category TEXT NOT NULL DEFAULT 'projects',
  icon TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE VIRTUAL TABLE IF NOT EXISTS note_search USING fts5(
    note_id UNINDEXED,
    title,
    body,
    tokenize = 'unicode61 remove_diacritics 2'
);
CREATE TABLE IF NOT EXISTS workspace_state (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    workspace_id TEXT NOT NULL UNIQUE,
    sequence INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE IF NOT EXISTS workspace_changes (
    sequence INTEGER PRIMARY KEY,
    resource_kind TEXT NOT NULL,
    resource_id TEXT NOT NULL,
    revision INTEGER NOT NULL,
    change_type TEXT NOT NULL CHECK (change_type IN ('created', 'updated', 'deleted')),
    occurred_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE IF NOT EXISTS agent_activity (
    agent TEXT PRIMARY KEY,
    note_id INTEGER,
    action TEXT NOT NULL CHECK (action IN ('reading', 'writing')),
    at REAL NOT NULL
);
CREATE TABLE IF NOT EXISTS agent_edits (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    note_id INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    agent TEXT NOT NULL,
    state TEXT NOT NULL DEFAULT 'applied' CHECK (state IN ('applied', 'undone')),
    after_revision INTEGER NOT NULL,
    changed TEXT NOT NULL,
    before_content TEXT NOT NULL,
    before_format TEXT NOT NULL,
    before_page_state TEXT NOT NULL,
    after_content TEXT NOT NULL,
    after_format TEXT NOT NULL,
    after_page_state TEXT NOT NULL,
    at REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS agent_edits_note ON agent_edits (note_id, after_revision);
CREATE TABLE IF NOT EXISTS secure_keys (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    key_id TEXT NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN ('keychain', 'passphrase', 'recovery')),
    version INTEGER NOT NULL DEFAULT 1,
    salt TEXT,
    params TEXT,
    wrapped TEXT NOT NULL,
    is_primary INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE IF NOT EXISTS note_embeddings (
    note_id INTEGER PRIMARY KEY REFERENCES notes(id) ON DELETE CASCADE,
    revision INTEGER NOT NULL,
    model TEXT NOT NULL,
    dims INTEGER NOT NULL,
    vector BLOB NOT NULL,
    text_hash TEXT NOT NULL,
    updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE IF NOT EXISTS mindmap_reminders (
    note_id INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
    node_id TEXT NOT NULL,
    label TEXT NOT NULL,
    due TEXT NOT NULL,
    fired INTEGER NOT NULL DEFAULT 0,
    done INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (note_id, node_id)
);
CREATE TABLE IF NOT EXISTS x_posts (
    seq INTEGER PRIMARY KEY AUTOINCREMENT,
    post_id TEXT NOT NULL UNIQUE,
    note_id INTEGER REFERENCES notes(id) ON DELETE SET NULL
);
CREATE TABLE IF NOT EXISTS x_notebook (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    notebook_id INTEGER REFERENCES notebooks(id) ON DELETE SET NULL
);
CREATE INDEX IF NOT EXISTS idx_workspace_changes_resource
ON workspace_changes(resource_kind, resource_id, sequence);
ALTER TABLE notes ADD COLUMN notebook_id INTEGER REFERENCES notebooks(id);
ALTER TABLE notes ADD COLUMN secure INTEGER NOT NULL DEFAULT 0;
ALTER TABLE notes ADD COLUMN secure_key_id TEXT;
ALTER TABLE notes ADD COLUMN seal_id TEXT;
ALTER TABLE notes ADD COLUMN sealed TEXT;
ALTER TABLE notes ADD COLUMN icon TEXT NOT NULL DEFAULT '';
ALTER TABLE notes ADD COLUMN icon_tint INTEGER NOT NULL DEFAULT 0;
CREATE UNIQUE INDEX IF NOT EXISTS idx_notes_resource_id ON notes(resource_id);
CREATE UNIQUE INDEX IF NOT EXISTS idx_notebooks_resource_id ON notebooks(resource_id);
"""


def hex_id(prefix: String) raises -> String:
    """prefix and 32 hex digits from the OS's randomness (uuid4().hex, as Personal Note names its rows)."""
    var out = prefix
    var b = random_bytes(16)
    for i in range(16):
        var v = Int(b[i])
        if i == 6:
            v = (v & 0x0F) | 0x40
        elif i == 8:
            v = (v & 0x3F) | 0x80
        out += String("0123456789abcdef")[byte=v >> 4 : (v >> 4) + 1]
        out += String("0123456789abcdef")[byte=v & 15 : (v & 15) + 1]
    return out


def has_notes(db: Database) -> Bool:
    """The file has Personal Note's tables."""
    try:
        return db.count("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'notes'") > 0
    except:
        return False


def make_notes_file(mut db: Database) raises:
    """Personal Note's tables in an empty file, with its first notebook ("My Notes") and the change log's rows, as a
    brand-new file of its own starts. A file that has them already is left as it is."""
    if has_notes(db):
        try:  # (goal 101 review 3, D-8972: as the web's services.py does on every connection; readers never block a save)
            db.exec("PRAGMA journal_mode = WAL")
        except:
            pass
        return
    if db.count("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table'") > 0:  # (some other program's database: nothing is added to it)
        raise Error("this isn't a notes file")
    db.exec("PRAGMA journal_mode = WAL")
    db.begin()
    try:
        db.exec(SCHEMA)
        _ = db.run("INSERT INTO workspace_state (id, workspace_id) VALUES (1, ?)", [hex_id("ws_")])
        var res = hex_id("res_")
        _ = db.run("INSERT INTO notebooks (resource_id, name, color) VALUES (?, 'My Notes', '#B86B4B')", [res])
        _ = db.run("UPDATE workspace_state SET sequence = sequence + 1, updated_at = CURRENT_TIMESTAMP WHERE id = 1", List[String]())
        _ = db.run("INSERT INTO workspace_changes (sequence, resource_kind, resource_id, revision, change_type) SELECT sequence, 'notebook', ?, 1, 'created' FROM workspace_state WHERE id = 1", [res])
        db.commit()
    except e:
        _ = db.rollback_quiet()
        raise e^


def changed(kind: String, id: Int, what: String, table: String = "notes") -> List[Followup]:
    """record_change: the workspace's sequence moves on and a row for this revision of the resource (read from its own row:
    id, or NEW_ROW)."""
    var out = List[Followup]()
    out.append(Followup("UPDATE workspace_state SET sequence = sequence + 1, updated_at = CURRENT_TIMESTAMP WHERE id = 1", List[SqlArg]()))
    out.append(Followup("INSERT INTO workspace_changes (sequence, resource_kind, resource_id, revision, change_type) SELECT (SELECT sequence FROM workspace_state WHERE id = 1), '" + kind
                        + "', resource_id, revision" + (" + 1" if what == "deleted" else "") + ", '" + what + "' FROM " + table + " WHERE id = ?", [int_arg(id)]))
    return out^


def default_notes_file() -> String:
    """Where a person's notes are when the app is told nothing else: the app's own data folder, readable by them alone
    (made when missing). Never Personal Note's own file: two apps on one file is a choice a person makes (PNOTE_DB)."""
    var dir = data_dir("pnote")
    _ = private_dir(dir)
    return dir + "/notes.db"


def empty_content(kind: String) -> String:
    return String(EMPTY_PAGE) if kind == "page" else (String(EMPTY_MAP) if kind == "mindmap" else String(EMPTY_CANVAS))


def make_note(mut db: Database, kind: String, title: String, notebook: Int, content: String = "", body: String = "") -> NewResult:
    """A new note (services.create_note): kind page | canvas | mindmap, in a notebook (0: the Inbox). content "": empty."""
    try:
        var s = RowNew("notes")
        s.set("resource_id", text_arg(hex_id("res_")))
        s.set("note_type", text_arg(kind))
        s.set("title", text_arg(title if title != "" else String("Untitled note")))
        s.set("content", text_arg(content if content != "" else empty_content(kind)))
        s.set("content_format", text_arg("page" if kind == "page" else ("mindmap" if kind == "mindmap" else "json-canvas")))
        s.then("UPDATE notes SET notebook_id = (SELECT id FROM notebooks WHERE id = ?) WHERE id = ?", [int_arg(notebook), int_arg(NEW_ROW)])
        s.then("INSERT INTO note_search (note_id, title, body) SELECT id, title, ? FROM notes WHERE id = ?",
               [text_arg(body if content != "" else (String("Central idea") if kind == "mindmap" else String(""))), int_arg(NEW_ROW)])
        for f in changed("note", NEW_ROW, "created"):
            s.after.append(f.copy())
        return new_row(db, s)
    except e:
        return NewResult(0, String(e))


def drop_note(mut db: Database, id: Int, revision: Int = -1, open_only: Bool = False) -> String:
    """A note and its index rows deleted (services.delete_note); "" or why not ("gone": not there, or (goal 102) no longer at
    `revision` ≥ 0, or locked when `open_only`, at the moment of the delete)."""
    var before = changed("note", id, "deleted")
    before.append(Followup("DELETE FROM note_search WHERE note_id = ?", [int_arg(id)]))
    for table in ["note_embeddings", "mindmap_reminders", "agent_edits"]:
        before.append(Followup("DELETE FROM " + String(table) + " WHERE note_id = ?", [int_arg(id)]))
    before.append(Followup("UPDATE x_posts SET note_id = NULL WHERE note_id = ?", [int_arg(id)]))
    var only_if = String(" AND revision = " + String(revision)) if revision >= 0 else String("")
    if open_only:
        only_if += " AND IFNULL(secure, 0) = 0"
    return drop_row(db, "notes", "id", id, before, only_if)


def set_note_icon(mut db: Database, id: Int, revision: Int, emoji: String, tint: Int) -> SaveResult:
    """A note's icon and tint ("" and 0: back to the guess from its title; services.set_note_icon), on the revision the caller has.
    The note keeps its place in the list."""
    var s = RowSave("notes", "id", id, "revision", revision)
    s.set("icon", text_arg(emoji))
    s.set("icon_tint", int_arg(tint if emoji != "" else 0))
    for f in changed("note", id, "updated"):
        s.after.append(f.copy())
    return save_row(db, s)


def make_notebook(mut db: Database, name: String, category: String) -> NewResult:
    """A new notebook on a shelf (services.create_notebook)."""
    try:
        var s = RowNew("notebooks")
        s.set("resource_id", text_arg(hex_id("res_")))
        s.set("name", text_arg(name if name != "" else String("Untitled notebook")))
        s.set("color", text_arg("#B86B4B"))
        s.set("category", text_arg(category))
        for f in changed("notebook", NEW_ROW, "created", "notebooks"):
            s.after.append(f.copy())
        return new_row(db, s)
    except e:
        return NewResult(0, String(e))


def change_notebook(mut db: Database, id: Int, name: String, category: String) -> String:
    """A notebook's name and shelf (services.update_notebook), on the revision its row has now; "" or why not."""
    var rev = row_revision(db, "notebooks", "id", id, "revision")
    if rev < 0:
        return "gone"
    var s = RowSave("notebooks", "id", id, "revision", rev)
    s.set("name", text_arg(name))
    s.set("category", text_arg(category))
    s.stamp("updated_at")
    for f in changed("notebook", id, "updated", "notebooks"):
        s.after.append(f.copy())
    var r = save_row(db, s)
    return "" if r.ok() else r.message


def drop_notebook(mut db: Database, id: Int) -> String:
    """A notebook deleted, its notes back in the Inbox at their next revisions (services.delete_notebook), all or nothing."""
    var before = List[Followup]()
    var ids = List[Int]()
    try:
        var q = db.prepare("SELECT id FROM notes WHERE notebook_id = ?")
        q.bind(1, id)
        while q.step():
            ids.append(q.int(0))
    except e:
        return String(e)
    before.append(Followup("UPDATE notes SET notebook_id = NULL, revision = revision + 1, updated_at = CURRENT_TIMESTAMP WHERE notebook_id = ?", [int_arg(id)]))
    for n in ids:
        for f in changed("note", n, "updated"):
            before.append(f.copy())
    for f in changed("notebook", id, "deleted", "notebooks"):
        before.append(f.copy())
    before.append(Followup("UPDATE x_notebook SET notebook_id = NULL WHERE notebook_id = ?", [int_arg(id)]))
    return drop_row(db, "notebooks", "id", id, before)


def file_note(mut db: Database, id: Int, revision: Int, notebook: Int) -> SaveResult:
    """A note filed into a notebook, or back to the Inbox (0) (services.move_note), on the revision the caller has."""
    var s = RowSave("notes", "id", id, "revision", revision)
    s.stamp("updated_at")
    s.read_back("updated_at")
    s.then("UPDATE notes SET notebook_id = (SELECT id FROM notebooks WHERE id = ?) WHERE id = ?", [int_arg(notebook), int_arg(id)])
    for f in changed("note", id, "updated"):
        s.after.append(f.copy())
    return save_row(db, s)


# ---------------------------------------------------------------- (goal 101) an agent's write: Siri, Shortcuts, the Services menu

comptime AGENT_EDITS_KEPT = 10  # (services.py: per note, older ones forgotten)


def _u16(s: String) -> Int:
    """UTF-16 units in `s` (what the web's page editor counts offsets in)."""
    var n = 0
    for b in s.as_bytes():
        if (b & 0xC0) != 0x80:
            n += 2 if b >= 0xF0 else 1
    return n


@fieldwise_init
struct AgentWrite(Copyable, Movable):
    var revision: Int  # the note's revision after the write (0: nothing written)
    var edit: Int  # its agent_edits row (0: none)
    var error: String  # why nothing was written ("" when it was)


def record_agent_activity(mut db: Database, agent: String, note: Int, action: String):
    """services.record_agent_activity: who is reading or writing which note now (the web shows it; it expires there)."""
    try:
        _ = db.run("INSERT INTO agent_activity (agent, note_id, action, at) VALUES (?, ?, ?, ?) ON CONFLICT(agent) DO UPDATE SET note_id = excluded.note_id, action = excluded.action, at = excluded.at",
                   [agent, String(note), action, String(wall_seconds())])
    except:
        pass


def agent_append_page(mut db: Database, id: Int, text: String, agent: String) -> AgentWrite:
    """services.append_text under as_agent(agent), for a page: a new paragraph at the end of its Markdown, the search index,
    the change log and an agent_edits row (before and after, so the app offers Show and Undo) in one transaction, on the
    revision the row has now. Canvases and secure notes are refused in words."""
    var words = String(text.strip("\n"))
    if String(words.strip()) == "":
        return AgentWrite(0, 0, "There's no text to add.")
    return agent_page_write(db, id, words, agent, False, -1)


def agent_write_page(mut db: Database, id: Int, text: String, agent: String, revision: Int = -1) -> AgentWrite:
    """services.write_page under as_agent(agent) (goal 102): a page's whole Markdown replaced, as agent_append_page records
    it (Show and Undo). `revision` ≥ 0: the revision the agent read; a note changed since is refused, never overwritten."""
    return agent_page_write(db, id, String(text.strip("\n")), agent, True, revision)


def agent_page_write(mut db: Database, id: Int, words: String, agent: String, replace: Bool, expect: Int) -> AgentWrite:
    """agent_append_page's and agent_write_page's one transaction: `words` added as a paragraph, or (replace) the whole text."""
    try:
        var q = db.prepare("SELECT note_type, content, content_format, page_state, revision, IFNULL(secure, 0), title FROM notes WHERE id = ?")
        q.bind(1, id)
        if not q.step():
            return AgentWrite(0, 0, "That note isn't there any more.")
        var title = q.text(6)
        if q.int(5) != 0:
            return AgentWrite(0, 0, "“" + title + "” is a secure note: " + agent + " can't write in it.")
        if q.text(0) != "page":
            return AgentWrite(0, 0, "“" + title + "” is a " + ("canvas" if q.text(0) == "canvas" else "mind map") + ": adding text from " + agent + " works on page notes for now.")
        var before = q.text(1)
        var fmt = q.text(2)
        var state = q.text(3)
        var rev = q.int(4)
        if expect >= 0 and expect != rev:
            return AgentWrite(0, 0, "“" + title + "” changed since revision " + String(expect) + " (it's at " + String(rev) + " now): read it again; nothing was written.")
        var j = Json.parse(before)
        var m = j.get(0, "markdown")
        if j.kind(m) != J_STRING:
            return AgentWrite(0, 0, "“" + title + "” couldn't be read as a page.")
        var md = j.text(m)
        var kept = String(md.rstrip("\n"))
        var now_md = words if replace else (kept + "\n\n" + words if kept != "" else words)
        if replace and now_md == md:
            return AgentWrite(rev, 0, "")  # (the same words: nothing to record)
        var after = patched(before, [Change("markdown", json_string(now_md))])
        var span = changed_span(md, now_md)
        var changed_json = '{"kind":"page","from":' + String(_u16(String(now_md[byte=0:span[0]]))) + ',"to":' + String(_u16(String(now_md[byte=0:span[1]]))) + "}"
        var s = RowSave("notes", "id", id, "revision", rev)
        s.set("content", text_arg(after))
        s.stamp("updated_at")
        s.then("DELETE FROM note_search WHERE note_id = ?", [int_arg(id)])
        s.then("INSERT INTO note_search (note_id, title, body) VALUES (?, ?, ?)", [int_arg(id), text_arg(title), text_arg(now_md)])
        s.then("INSERT INTO agent_edits (note_id, agent, after_revision, changed, before_content, before_format, before_page_state, after_content, after_format, after_page_state, at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
               [int_arg(id), text_arg(agent), int_arg(rev + 1), text_arg(changed_json), text_arg(before), text_arg(fmt), text_arg(state), text_arg(after), text_arg(fmt), text_arg(state), text_arg(String(wall_seconds()))])
        s.then("DELETE FROM agent_edits WHERE note_id = ? AND id NOT IN (SELECT id FROM agent_edits WHERE note_id = ? ORDER BY id DESC LIMIT " + String(AGENT_EDITS_KEPT) + ")", [int_arg(id), int_arg(id)])
        for f in changed("note", id, "updated"):
            s.after.append(f.copy())
        var r = save_row(db, s)
        if not r.ok():
            return AgentWrite(0, 0, "The note changed while it was being written; nothing was added (" + r.message + ").")
        var edit = db.count("SELECT IFNULL(MAX(id), 0) FROM agent_edits WHERE note_id = " + String(id) + " AND after_revision = " + String(rev + 1))
        record_agent_activity(db, agent, id, "writing")
        return AgentWrite(rev + 1, edit, "")
    except e:
        return AgentWrite(0, 0, String(e))

# Personal Note's actions with no window (goal 102): what MCP (`pnote --mcp`), the command line (`pnote do`) and the window's
# own data actions perform, straight on the notes file. The window needs nothing from here to stay in step: it watches the
# file and its WAL (goal 82 M7) and reads other apps' writes again (WebShell.refresh), and an agent's page writes are
# agent_edits rows it offers Show and Undo for. Secure notes are the app's alone: an agent sees their titles, never their
# words, and can't change or delete them (personalnotev2 personal_note_cli.py's agent_view and refuse_agent_on_secure).
# Actions that need the window (opens_app, needs_app) aren't performed here (mojoui.actions Action.headless).

from mojoui.actions import Actions, ActionCall, ActionResult
from mojoui.mcp import ActionPerformer, ResourceProvider, ResourceText, resource_entry
from mojoui.sqlite import Database
from mojoui.docstore import RowSave, text_arg, int_arg, save_row
from mojoui.json import Json, json_string, J_STRING
from pnstore import has_notes, make_notes_file, make_note, drop_note, make_notebook, file_note, set_note_icon, changed, agent_append_page, agent_write_page, record_agent_activity

comptime LIST_MAX = 500  # (list_notes: at most this many per call)
comptime RESOURCE_PAGE = 50  # (resources/list: per page)


def has_all(text: String, tokens: List[String]) -> Bool:
    var t = text.lower()
    for k in tokens:
        if t.find(k).or_else(-1) < 0:
            return False
    return True


def fts_words(q: String) -> List[String]:
    """The words of what was typed (letters, digits and _ ; services.WORD_PATTERN), for the search index."""
    var out = List[String]()
    var cur = String("")
    for c in q.codepoint_slices():
        var b = c.as_bytes()
        var word = len(b) > 1 or (b[0] >= 48 and b[0] <= 57) or (b[0] >= 65 and b[0] <= 90) or (b[0] >= 97 and b[0] <= 122) or b[0] == 95
        if word:
            cur += String(c)
        elif cur != "":
            out.append(cur)
            cur = ""
    if cur != "":
        out.append(cur)
    return out^


def title_from(text: String) -> String:
    """A note's title from its text: the first line that has words, without a heading's #s, at most 80 characters."""
    for line in text.split("\n"):
        var t = String(String(line).strip())
        while t.startswith("#"):
            t = String(String(t[byte=1:]).strip())
        if t != "":
            if t.byte_length() > 80:
                var cut = 80
                while cut > 0 and (t.as_bytes()[cut] & 0xC0) == 0x80:
                    cut -= 1
                t = String(t[byte=0:cut]) + "…"
            return t
    return "Untitled note"


def shell_word(w: String) -> String:
    """`w` as one word for a POSIX shell: as it is when it's plain, else in single quotes (a quote inside as '\\'')."""
    var plain = w.byte_length() > 0
    for b in w.as_bytes():
        if not ((b >= 48 and b <= 57) or (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or b == 47 or b == 46 or b == 45 or b == 95 or b == 58 or b == 43 or b == 61 or b == 64 or b == 44):
            plain = False
    if plain:
        return w
    return "'" + w.replace("'", "'\\''") + "'"


def page_markdown(content: String) raises -> String:
    """A page's words (a content that isn't a page's raises: an empty page would be saved over it)."""
    var j = Json.parse(content)
    var m = j.get(0, "markdown")
    if j.kind(m) != J_STRING:
        raise Error("not a page (it has no markdown)")
    return j.text(m)


@fieldwise_init
struct NoteRow(Copyable, Movable):
    var id: Int
    var title: String
    var kind: String
    var notebook: Int
    var revision: Int
    var updated: String
    var secure: Bool

    def json(self) -> String:
        return ('{"id":' + String(self.id) + ',"title":' + json_string(self.title) + ',"kind":' + json_string(self.kind)
                + ',"notebook":' + String(self.notebook) + ',"revision":' + String(self.revision) + ',"updated":' + json_string(self.updated)
                + ',"secure":' + ("true" if self.secure else "false") + "}")


comptime ROW_SQL = "SELECT id, title, note_type, IFNULL(notebook_id, 0), revision, updated_at, IFNULL(secure, 0) FROM notes"


struct PnService(ActionPerformer, ResourceProvider, Movable):
    """The notes file and who is asking (the agent's name goes in agent_edits and agent_activity)."""

    var db: Database
    var path: String
    var agent: String

    def __init__(out self, path: String, agent: String = "An agent") raises:
        self.path = path
        self.db = Database(path)
        self.agent = agent
        if not has_notes(self.db):
            make_notes_file(self.db)
        else:
            self.db.exec("PRAGMA journal_mode = WAL")  # (review: as the app opens it, whoever made the file)

    def __init__(out self, db: Database, path: String, agent: String):
        """On a connection the caller already has (the window's: a copy shares it)."""
        self.db = db.copy()
        self.path = path
        self.agent = agent

    def row(mut self, id: Int) raises -> Optional[NoteRow]:
        var q = self.db.prepare(String(ROW_SQL) + " WHERE id = ?")
        q.bind(1, id)
        if not q.step():
            return None
        return NoteRow(q.int(0), q.text(1), q.text(2), q.int(3), q.int(4), q.text(5), q.int(6) != 0)

    def find(mut self, call: ActionCall) raises -> Optional[NoteRow]:
        """The note a call means: its `id`, else the best match for the words of `note` (the same title first, then the newest
        whose title holds every word)."""
        if call.has("id"):
            return self.row(call.integer("id"))
        var w = String(call.text("note").strip()).lower()
        if w == "":
            return None
        var tokens = List[String]()
        for t in w.split(" "):
            if String(t) != "":
                tokens.append(String(t))
        var best = -1
        var q = self.db.prepare("SELECT id, title FROM notes ORDER BY updated_at DESC, id DESC")
        while q.step():
            var t = q.text(1).lower()
            if t == w:
                best = q.int(0)
                break
            if best < 0 and has_all(t, tokens):
                best = q.int(0)
        if best < 0:
            return None
        return self.row(best)

    def perform(mut self, call: ActionCall) -> ActionResult:
        if call.source != "":
            self.agent = call.source  # (who asked: "Claude Code via MCP", "Command line", "Shortcuts"; named in agent_edits)
        try:
            return self.perform_or_raise(call)
        except e:
            return ActionResult.failed(String(e))

    def perform_or_raise(mut self, call: ActionCall) raises -> ActionResult:
        var n = call.name
        if n == "status":
            var notes = self.db.count("SELECT COUNT(*) FROM notes")
            var books = self.db.count("SELECT COUNT(*) FROM notebooks")
            var secure = self.db.count("SELECT COUNT(*) FROM notes WHERE IFNULL(secure, 0) != 0")
            return ActionResult.data(String(notes) + " notes in " + String(books) + " notebooks (" + self.path + ")",
                                     '{"file":' + json_string(self.path) + ',"notes":' + String(notes) + ',"notebooks":' + String(books) + ',"secure":' + String(secure) + "}")
        if n == "list_notebooks":
            var q = self.db.prepare("SELECT b.id, b.name, b.category, (SELECT COUNT(*) FROM notes WHERE notebook_id = b.id) FROM notebooks b ORDER BY b.category, b.name")
            var j = String("")
            var names = String("")
            var k = 0
            while q.step():
                j += ("," if k > 0 else "") + '{"id":' + String(q.int(0)) + ',"name":' + json_string(q.text(1)) + ',"section":' + json_string(q.text(2)) + ',"notes":' + String(q.int(3)) + "}"
                names += (", " if k > 0 else "") + q.text(1)
                k += 1
            var inbox = self.db.count("SELECT COUNT(*) FROM notes WHERE notebook_id IS NULL")
            return ActionResult.data(String(k) + " notebooks: " + names + "; " + String(inbox) + " notes in the Inbox", '{"inbox":' + String(inbox) + ',"notebooks":[' + j + "]}")
        if n == "create_notebook":
            var name = String(call.text("name").strip())
            if name == "":
                return ActionResult.failed("A notebook needs a name.")
            var made = make_notebook(self.db, name, call.text("section", "projects"))
            if made.id == 0:
                return ActionResult.failed("Couldn't make the notebook: " + made.message)
            return ActionResult.done("Made the notebook “" + name + "” (number " + String(made.id) + ").")
        if n == "list_notes":
            var limit = min(max(1, call.integer("limit", 50)), LIST_MAX)
            var where = String("")
            var book = call.integer("notebook", 0)
            if call.has("notebook"):
                where = " WHERE notebook_id IS NULL" if book == 0 else String(" WHERE notebook_id = ?")
            var q = self.db.prepare(String(ROW_SQL) + where + " ORDER BY updated_at DESC, id DESC LIMIT ? OFFSET ?")
            var at = 1
            if call.has("notebook") and book != 0:
                q.bind(1, book)
                at = 2
            q.bind(at, limit)
            q.bind(at + 1, max(0, call.integer("offset", 0)))
            var j = String("")
            var k = 0
            while q.step():
                var r = NoteRow(q.int(0), q.text(1), q.text(2), q.int(3), q.int(4), q.text(5), q.int(6) != 0)
                j += ("," if k > 0 else "") + r.json()
                k += 1
            return ActionResult.data(String(k) + (" note" if k == 1 else " notes"), '{"notes":[' + j + "]}")
        if n == "search_notes":
            return self.search(String(call.text("query").strip()), max(1, call.integer("limit", 10)))
        if n == "read_note":
            var r = self.find(call)
            if not r:
                return ActionResult.failed("There's no such note.")
            var note = r.value().copy()
            if note.secure:
                return ActionResult.failed("“" + note.title + "” is a secure note: agents can't read it.")
            var text = self.words(note)
            record_agent_activity(self.db, self.agent, note.id, "reading")
            var j = note.json()
            return ActionResult.data(text, String(j[byte = 0 : j.byte_length() - 1]) + ',"text":' + json_string(text) + "}")  # (ascii: our own JSON's })
        if n == "add_note" or n == "add_note_from_text":
            var text = call.text("text")
            var title = String(call.text("title").strip())
            if title == "":
                title = title_from(text)
            var made = make_note(self.db, "page", title, 0)
            if made.id == 0:
                return ActionResult.failed("Couldn't make the note: " + made.message)
            if String(text.strip()) != "":
                var w = agent_append_page(self.db, made.id, text, self.agent)
                if w.error != "":
                    return ActionResult.failed("“" + title + "” was made, but its text wasn't written: " + w.error)
            return ActionResult.done("Added “" + title + "” (number " + String(made.id) + ") to Personal Note.")
        if n == "append_to_note":
            var r = self.find(call)
            if not r:
                return ActionResult.failed("No note's title matches “" + call.text("note") + "”.")
            var w = agent_append_page(self.db, r.value().id, call.text("text"), self.agent)
            if w.error != "":
                return ActionResult.failed(w.error)
            return ActionResult.done("Added to “" + r.value().title + "” (revision " + String(w.revision) + ").")
        if n == "write_note":
            var r = self.find(call)
            if not r:
                return ActionResult.failed("There's no such note.")
            var rev = call.integer("revision", -1)
            if rev < 0:
                return ActionResult.failed("write_note needs the revision read_note returned (0 or more), so a note changed since isn't overwritten.")
            var w = agent_write_page(self.db, r.value().id, call.text("text"), self.agent, rev)
            if w.error != "":
                return ActionResult.failed(w.error)
            return ActionResult.done("Wrote “" + r.value().title + "” (revision " + String(w.revision) + ")." if w.edit != 0 else "“" + r.value().title + "” already says that; nothing changed.")
        if n == "update_note" or n == "move_note" or n == "delete_note":
            var r = self.find(call)
            if not r:
                return ActionResult.failed("There's no such note.")
            var note = r.value().copy()
            if note.secure:
                return ActionResult.failed("“" + note.title + "” is a secure note: only Personal Note itself can change it.")
            if n == "move_note":
                var to = call.integer("notebook", 0)
                var where = String("the Inbox")
                if to != 0:
                    var q = self.db.prepare("SELECT name FROM notebooks WHERE id = ?")
                    q.bind(1, to)
                    if not q.step():
                        return ActionResult.failed("There's no notebook number " + String(to) + ".")
                    where = "“" + q.text(0) + "”"
                var s = file_note(self.db, note.id, note.revision, to)
                if not s.ok():
                    return ActionResult.failed("Couldn't move “" + note.title + "”: " + s.message)
                return ActionResult.done("Moved “" + note.title + "” to " + where + ".")
            if n == "delete_note":
                if call.text("title") != note.title:
                    return ActionResult.failed("The title given isn't note " + String(note.id) + "'s (“" + note.title + "”): nothing was deleted.")
                var why = drop_note(self.db, note.id, note.revision, True)  # (review: checked again inside the delete)
                if why == "gone":
                    return ActionResult.failed("“" + note.title + "” changed or was locked just now; nothing was deleted. Read it again.")
                if why != "":
                    return ActionResult.failed("Couldn't delete “" + note.title + "”: " + why)
                return ActionResult.done("Deleted “" + note.title + "”.")
            var did = List[String]()  # update_note
            var rev = note.revision
            if call.has("title") and String(call.text("title").strip()) != "" and String(call.text("title").strip()) != note.title:
                var t = String(call.text("title").strip())
                var s = RowSave("notes", "id", note.id, "revision", rev)
                s.set("title", text_arg(t))
                s.stamp("updated_at")
                for f in changed("note", note.id, "updated"):
                    s.after.append(f.copy())
                s.then("UPDATE note_search SET title = ? WHERE note_id = ?", [text_arg(t), int_arg(note.id)])
                var sr = save_row(self.db, s)
                if not sr.ok():
                    return ActionResult.failed("Couldn't rename “" + note.title + "”: " + sr.message)
                rev = sr.revision
                did.append("renamed it “" + t + "”")
            if call.has("icon") and String(call.text("icon").strip()) != "":
                var ir = set_note_icon(self.db, note.id, rev, String(call.text("icon").strip()), 0)
                if not ir.ok():
                    return ActionResult.failed("Couldn't change the icon: " + ir.message)
                did.append("gave it the icon " + String(call.text("icon").strip()))
            if len(did) == 0:
                return ActionResult.failed("Nothing to change: give a new title or an icon.")
            return ActionResult.done("Note " + String(note.id) + ": " + " and ".join(did) + ".")
        return ActionResult.failed("Personal Note can't do “" + n + "” without its window.")

    # ---- MCP resources: notes as note:///<number>, newest first (secure ones left out, and never read)

    def has_resources(self) -> Bool:
        return True

    def list_resources(mut self, cursor: String) -> Tuple[String, String]:
        var at = 0
        try:
            at = max(0, Int(cursor)) if cursor != "" else 0
        except:
            at = 0
        var out = String("[")
        var k = 0
        try:
            var q = self.db.prepare(String(ROW_SQL) + " WHERE IFNULL(secure, 0) = 0 ORDER BY updated_at DESC, id DESC LIMIT ? OFFSET ?")
            q.bind(1, RESOURCE_PAGE + 1)
            q.bind(2, at)
            while q.step():
                if k == RESOURCE_PAGE:
                    return (out + "]", String(at + RESOURCE_PAGE))
                var kind = q.text(2)
                out += ("," if k > 0 else "") + resource_entry("note:///" + String(q.int(0)), q.text(1), "text/markdown" if kind == "page" else "text/plain",
                                                               q.text(1), ("A page" if kind == "page" else ("A canvas" if kind == "canvas" else "A mind map")) + ", edited " + q.text(5))
                k += 1
        except:
            pass
        return (out + "]", String(""))

    def read_resource(mut self, uri: String, source: String) raises -> ResourceText:
        if not uri.startswith("note:///"):
            raise Error("Personal Note's resources are note:///<number>; there's nothing at " + uri)
        var id: Int
        try:
            id = Int(String(uri[byte=8:]))
        except:
            raise Error("There's no note at " + uri)
        var r = self.row(id)
        if not r:
            raise Error("There's no note at " + uri)
        if r.value().secure:
            raise Error("“" + r.value().title + "” is a secure note: agents can't read it.")
        record_agent_activity(self.db, source if source != "" else self.agent, id, "reading")
        return ResourceText(uri, "text/markdown" if r.value().kind == "page" else "text/plain", self.words(r.value()))

    def words(mut self, note: NoteRow) raises -> String:
        """A note's words: a page's Markdown; a canvas's or mind map's text as the search index holds it."""
        var q = self.db.prepare("SELECT content FROM notes WHERE id = ?")
        q.bind(1, note.id)
        if not q.step():
            return ""
        if note.kind == "page":
            return page_markdown(q.text(0))
        var s = self.db.prepare("SELECT body FROM note_search WHERE note_id = ?")
        s.bind(1, note.id)
        return s.text(0) if s.step() else String("")

    def search(mut self, q: String, limit: Int) raises -> ActionResult:
        """The window's order (WebShell.find_notes): titles holding every word, newest first, then the words' index (FTS5,
        best first). Secure notes match by title only, with no words shown. (The words in pictures are the window's: Vision
        runs in the app.)"""
        var tokens = List[String]()
        for t in q.lower().split(" "):
            if String(t) != "":
                tokens.append(String(t))
        if len(tokens) == 0:
            return ActionResult.failed("Give some words to look for.")
        var ids = List[Int]()
        var snips = List[String]()
        var tq = self.db.prepare("SELECT id, title FROM notes ORDER BY updated_at DESC, id DESC")
        while tq.step() and len(ids) < limit:
            if has_all(tq.text(1), tokens):
                ids.append(tq.int(0))
                snips.append("")
        var match_ = String("")
        for t in fts_words(q):
            match_ += ("" if match_ == "" else " AND ") + '"' + t + '"'
        if match_ != "":
            var st = self.db.prepare("SELECT CAST(note_search.note_id AS INTEGER), snippet(note_search, 2, '', '', ' … ', 18), IFNULL(notes.secure, 0) FROM note_search JOIN notes ON notes.id = CAST(note_search.note_id AS INTEGER) WHERE note_search MATCH ? ORDER BY bm25(note_search), notes.updated_at DESC LIMIT 30")
            st.bind(1, match_)
            while st.step():
                var id = st.int(0)
                var k = -1
                for i in range(len(ids)):
                    if ids[i] == id:
                        k = i
                if st.int(2) != 0:
                    continue
                var snip = " ".join(st.text(1).split())
                if k >= 0:
                    if snips[k] == "":
                        snips[k] = snip
                elif len(ids) < limit:
                    ids.append(id)
                    snips.append(snip)
        if len(ids) == 0:
            return ActionResult.data("No note holds “" + q + "”.", '{"items":[]}')
        var j = String("")
        var names = String("")
        for k in range(len(ids)):
            var r = self.row(ids[k])
            if not r:
                continue
            ref n = r.value()
            j += ("," if j != "" else "") + '{"id":' + String(n.id) + ',"title":' + json_string(n.title) + ',"kind":' + json_string(n.kind) + ',"snippet":' + json_string(snips[k] if not n.secure else String("")) + "}"
            if k < 5:
                names += (", " if k > 0 else "") + n.title
        return ActionResult.data(String(len(ids)) + (" note: " if len(ids) == 1 else " notes: ") + names + ("…" if len(ids) > 5 else ""), '{"items":[' + j + "]}")


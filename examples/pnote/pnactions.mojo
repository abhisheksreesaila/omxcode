# Personal Note's actions (goal 101): declared once here (mojoui.actions), answered by WebShell.perform in update(). Siri,
# Shortcuts and Spotlight read them through examples/pnote/Intents.swift and the Services menu through Info.extra.plist,
# both written from this list (examples/pnote/gen_apple.mojo; scripts/gen_apple.sh pnote --check fails when they're stale).
# Goal 102 publishes the same list as MCP tools and a command line (pnservice.mojo performs them with no window). Never rename an action: transports publish names.

from mojoui.actions import Actions, Action

comptime APP_NAME = "Personal Note"
comptime ACTIVITY = "com.mojoui.pnote.note"  # (the note open now, for Handoff: Info.plist NSUserActivityTypes)


def pnote_actions() -> Actions:
    var a = Actions(APP_NAME)
    try:
        a.add(Action("add_note", "Add note", "Adds a page note with a title and text to Personal Note.")
              .text("title", "Title", "The new note's title")
              .text("text", "Text", "What the note says", required=False)
              .changes_data().say("Add a note in {app}").symbol("note.text.badge.plus"))
        a.add(Action("add_note_from_text", "Add note from text", "Adds a page note whose title is the text's first line (the Services menu's selection).")
              .text("text", "Text", "What the note says")
              .changes_data().symbol("text.badge.plus"))
        a.add(Action("append_to_note", "Append to note", "Adds text at the end of a page note found by its title.")
              .text("note", "Note", "Words of the note's title (the best match is used)")
              .text("text", "Text", "What to add, as a new paragraph")
              .changes_data().say("Append to a note in {app}").symbol("text.append"))
        a.add(Action("search_notes", "Search notes", "Finds notes whose title or words hold every word, the words in their pictures too.")
              .text("query", "Words", "The words to look for")
              .integer("limit", "Most results", "How many notes at most (10 when not given)", required=False)
              .returns_json().say("Search notes in {app}").symbol("magnifyingglass"))
        a.add(Action("open_note", "Open note", "Opens a note in Personal Note, found by its title or its number.")
              .text("title", "Title", "Words of the note's title", required=False)
              .integer("id", "Number", "The note's number", required=False)
              .text("item", "Item", "The note as Spotlight and Handoff name it (\"<notes file>:<number>\")", required=False)
              .opens_app().say("Open a note in {app}").symbol("doc.text"))
        a.add(Action("new_note", "New note", "Opens a new canvas note in Personal Note.")
              .changes_data().opens_app().in_dock().say("Make a new note in {app}").symbol("square.and.pencil"))
        a.add(Action("translate_text", "Translate text", "Translates text on this Mac with Apple's on-device translation (language packs you downloaded).")
              .text("text", "Text", "What to translate")
              .text("to", "Into", "The language to translate into, as a code (es, fr, de, ja…)")
              .text("from_language", "From", "The text's language as a code (en when not given)", required=False)
              .needs_app().symbol("character.bubble"))
        # (goal 102) the web app's agent command line, as tools (personal_note_cli.py): MCP, `pnote do`, and Shortcuts
        a.add(Action("status", "Notes file status", "Where Personal Note's notes file is and how many notes and notebooks it holds.")
              .returns_json().symbol("info.circle"))
        a.add(Action("list_notebooks", "List notebooks", "Every notebook with its number, name, section (projects, areas, resources, archive) and how many notes it holds.")
              .returns_json().symbol("books.vertical"))
        a.add(Action("create_notebook", "Create notebook", "Makes a notebook in one of the sections.")
              .text("name", "Name", "The notebook's name")
              .text("section", "Section", "projects, areas, resources or archive (projects when not given)", required=False, choices=["projects", "areas", "resources", "archive"])
              .changes_data().symbol("folder.badge.plus"))
        a.add(Action("list_notes", "List notes", "Notes newest first: number, title, kind (page, canvas, mindmap), notebook, revision, when edited, whether secure.")
              .integer("notebook", "Notebook", "Only this notebook's notes (its number; 0 for the Inbox)", required=False)
              .integer("limit", "Most results", "How many at most (50 when not given)", required=False)
              .integer("offset", "Skip", "How many of the newest to skip, for the next page", required=False)
              .returns_json().symbol("list.bullet"))
        a.add(Action("read_note", "Read note", "A note's words (a page's Markdown; a canvas's or mind map's text) with its number, title, kind and revision. Secure notes are refused.")
              .integer("id", "Number", "The note's number", required=False)
              .text("note", "Note", "Words of the note's title, when the number isn't known", required=False)
              .returns_json().symbol("doc.plaintext"))
        a.add(Action("write_note", "Write note", "Replaces a page note's whole text (Markdown), as an agent's edit the app can undo. It needs the revision read_note returned: a note changed since is refused, not overwritten.")
              .integer("id", "Number", "The page note's number")
              .text("text", "Text", "The note's new text, in Markdown")
              .integer("revision", "Revision", "The revision read_note returned")
              .changes_data().destructive().symbol("square.and.pencil"))
        a.add(Action("update_note", "Rename or change a note's icon", "Gives a note a new title or emoji icon.")
              .integer("id", "Number", "The note's number")
              .text("title", "Title", "The new title", required=False)
              .text("icon", "Icon", "An emoji for the note's icon", required=False)
              .changes_data().symbol("pencil"))
        a.add(Action("move_note", "Move note", "Files a note in a notebook, or back in the Inbox.")
              .integer("id", "Number", "The note's number")
              .integer("notebook", "Notebook", "The notebook's number (0 or not given: the Inbox)", required=False)
              .changes_data().symbol("folder"))
        a.add(Action("delete_note", "Delete note", "Deletes a note for good. The title must be given exactly as a check; secure notes are refused.")
              .integer("id", "Number", "The note's number")
              .text("title", "Title", "The note's exact title, as a check")
              .changes_data().destructive().symbol("trash"))
    except e:
        print("PNOTE ERROR: actions: " + String(e), flush=True)
    a.selection = "add_note_from_text"
    a.selection_param = "text"
    a.selection_title = "New Personal Note from Selection"
    a.opener = "open_note"
    a.opener_param = "item"
    a.activity = ACTIVITY
    return a^

# Personal Note's actions (goal 101): declared once here (mojoui.actions), answered by WebShell.perform in update(). Siri,
# Shortcuts and Spotlight read them through examples/pnote/Intents.swift and the Services menu through Info.extra.plist,
# both written from this list (examples/pnote/gen_apple.mojo; scripts/gen_apple.sh pnote --check fails when they're stale).
# The next goal publishes the same list as MCP tools and a command line. Never rename an action: transports publish names.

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
              .symbol("character.bubble"))
    except e:
        print("PNOTE ERROR: actions: " + String(e), flush=True)
    a.selection = "add_note_from_text"
    a.selection_param = "text"
    a.selection_title = "New Personal Note from Selection"
    a.opener = "open_note"
    a.opener_param = "item"
    a.activity = ACTIVITY
    return a^

// GENERATED from Personal Note's action registry by mojoui.appleintents.intents_swift (goal 101): don't edit.
// Regenerate: scripts/gen_apple.sh pnote
// Each perform() sends the action's name and its arguments as JSON to the app's update() (omxIntentAsk, bridge/swift/AppleIntents.swift).
import AppIntents
import Foundation

struct AddNoteIntent: AppIntent {
    static var title: LocalizedStringResource = "Add note"
    static var description = IntentDescription("Adds a page note with a title and text to Personal Note.")
    static var openAppWhenRun: Bool = false
    @Parameter(title: "Title", description: "The new note's title") var p_title: String
    @Parameter(title: "Text", description: "What the note says") var p_text: String?

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        var args: [String: Any] = [:]
        args["title"] = p_title
        if let v = p_text { args["text"] = v }
        let answer = await omxIntentAsk("add_note", omxActionArgs(args))
        omxIntentKeep("add_note", answer)
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }
}

struct AddNoteFromTextIntent: AppIntent {
    static var title: LocalizedStringResource = "Add note from text"
    static var description = IntentDescription("Adds a page note whose title is the text's first line (the Services menu's selection).")
    static var openAppWhenRun: Bool = false
    @Parameter(title: "Text", description: "What the note says") var p_text: String

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        var args: [String: Any] = [:]
        args["text"] = p_text
        let answer = await omxIntentAsk("add_note_from_text", omxActionArgs(args))
        omxIntentKeep("add_note_from_text", answer)
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }
}

struct AppendToNoteIntent: AppIntent {
    static var title: LocalizedStringResource = "Append to note"
    static var description = IntentDescription("Adds text at the end of a page note found by its title.")
    static var openAppWhenRun: Bool = false
    @Parameter(title: "Note", description: "Words of the note's title (the best match is used)") var p_note: String
    @Parameter(title: "Text", description: "What to add, as a new paragraph") var p_text: String

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        var args: [String: Any] = [:]
        args["note"] = p_note
        args["text"] = p_text
        let answer = await omxIntentAsk("append_to_note", omxActionArgs(args))
        omxIntentKeep("append_to_note", answer)
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }
}

struct SearchNotesIntent: AppIntent {
    static var title: LocalizedStringResource = "Search notes"
    static var description = IntentDescription("Finds notes whose title or words hold every word, the words in their pictures too.")
    static var openAppWhenRun: Bool = false
    @Parameter(title: "Words", description: "The words to look for") var p_query: String
    @Parameter(title: "Most results", description: "How many notes at most (10 when not given)") var p_limit: Int?

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        var args: [String: Any] = [:]
        args["query"] = p_query
        if let v = p_limit { args["limit"] = v }
        let answer = await omxIntentAsk("search_notes", omxActionArgs(args))
        omxIntentKeep("search_notes", answer)
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }
}

struct OpenNoteIntent: AppIntent {
    static var title: LocalizedStringResource = "Open note"
    static var description = IntentDescription("Opens a note in Personal Note, found by its title or its number.")
    static var openAppWhenRun: Bool = true
    @Parameter(title: "Title", description: "Words of the note's title") var p_title: String?
    @Parameter(title: "Number", description: "The note's number") var p_id: Int?
    @Parameter(title: "Item", description: "The note as Spotlight and Handoff name it (\"<notes file>:<number>\")") var p_item: String?

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        var args: [String: Any] = [:]
        if let v = p_title { args["title"] = v }
        if let v = p_id { args["id"] = v }
        if let v = p_item { args["item"] = v }
        let answer = await omxIntentAsk("open_note", omxActionArgs(args))
        omxIntentKeep("open_note", answer)
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }
}

struct NewNoteIntent: AppIntent {
    static var title: LocalizedStringResource = "New note"
    static var description = IntentDescription("Opens a new canvas note in Personal Note.")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        var args: [String: Any] = [:]
        let answer = await omxIntentAsk("new_note", omxActionArgs(args))
        omxIntentKeep("new_note", answer)
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }
}

struct TranslateTextIntent: AppIntent {
    static var title: LocalizedStringResource = "Translate text"
    static var description = IntentDescription("Translates text on this Mac with Apple's on-device translation (language packs you downloaded).")
    static var openAppWhenRun: Bool = false
    @Parameter(title: "Text", description: "What to translate") var p_text: String
    @Parameter(title: "Into", description: "The language to translate into, as a code (es, fr, de, ja…)") var p_to: String
    @Parameter(title: "From", description: "The text's language as a code (en when not given)") var p_from_language: String?

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        var args: [String: Any] = [:]
        args["text"] = p_text
        args["to"] = p_to
        if let v = p_from_language { args["from_language"] = v }
        let answer = await omxIntentAsk("translate_text", omxActionArgs(args))
        omxIntentKeep("translate_text", answer)
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }
}

struct StatusIntent: AppIntent {
    static var title: LocalizedStringResource = "Notes file status"
    static var description = IntentDescription("Where Personal Note's notes file is and how many notes and notebooks it holds.")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        var args: [String: Any] = [:]
        let answer = await omxIntentAsk("status", omxActionArgs(args))
        omxIntentKeep("status", answer)
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }
}

struct ListNotebooksIntent: AppIntent {
    static var title: LocalizedStringResource = "List notebooks"
    static var description = IntentDescription("Every notebook with its number, name, section (projects, areas, resources, archive) and how many notes it holds.")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        var args: [String: Any] = [:]
        let answer = await omxIntentAsk("list_notebooks", omxActionArgs(args))
        omxIntentKeep("list_notebooks", answer)
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }
}

struct CreateNotebookIntent: AppIntent {
    static var title: LocalizedStringResource = "Create notebook"
    static var description = IntentDescription("Makes a notebook in one of the sections.")
    static var openAppWhenRun: Bool = false
    @Parameter(title: "Name", description: "The notebook's name") var p_name: String
    @Parameter(title: "Section", description: "projects, areas, resources or archive (projects when not given) (projects, areas, resources, archive)") var p_section: String?

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        var args: [String: Any] = [:]
        args["name"] = p_name
        if let v = p_section { args["section"] = v }
        let answer = await omxIntentAsk("create_notebook", omxActionArgs(args))
        omxIntentKeep("create_notebook", answer)
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }
}

struct ListNotesIntent: AppIntent {
    static var title: LocalizedStringResource = "List notes"
    static var description = IntentDescription("Notes newest first: number, title, kind (page, canvas, mindmap), notebook, revision, when edited, whether secure.")
    static var openAppWhenRun: Bool = false
    @Parameter(title: "Notebook", description: "Only this notebook's notes (its number; 0 for the Inbox)") var p_notebook: Int?
    @Parameter(title: "Most results", description: "How many at most (50 when not given)") var p_limit: Int?
    @Parameter(title: "Skip", description: "How many of the newest to skip, for the next page") var p_offset: Int?

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        var args: [String: Any] = [:]
        if let v = p_notebook { args["notebook"] = v }
        if let v = p_limit { args["limit"] = v }
        if let v = p_offset { args["offset"] = v }
        let answer = await omxIntentAsk("list_notes", omxActionArgs(args))
        omxIntentKeep("list_notes", answer)
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }
}

struct ReadNoteIntent: AppIntent {
    static var title: LocalizedStringResource = "Read note"
    static var description = IntentDescription("A note's words (a page's Markdown; a canvas's or mind map's text) with its number, title, kind and revision. Secure notes are refused.")
    static var openAppWhenRun: Bool = false
    @Parameter(title: "Number", description: "The note's number") var p_id: Int?
    @Parameter(title: "Note", description: "Words of the note's title, when the number isn't known") var p_note: String?

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        var args: [String: Any] = [:]
        if let v = p_id { args["id"] = v }
        if let v = p_note { args["note"] = v }
        let answer = await omxIntentAsk("read_note", omxActionArgs(args))
        omxIntentKeep("read_note", answer)
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }
}

struct WriteNoteIntent: AppIntent {
    static var title: LocalizedStringResource = "Write note"
    static var description = IntentDescription("Replaces a page note's whole text (Markdown), as an agent's edit the app can undo. Give the revision read_note returned: a note changed since is refused, not overwritten.")
    static var openAppWhenRun: Bool = false
    @Parameter(title: "Number", description: "The page note's number") var p_id: Int
    @Parameter(title: "Text", description: "The note's new text, in Markdown") var p_text: String
    @Parameter(title: "Revision", description: "The revision read_note returned") var p_revision: Int?

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        var args: [String: Any] = [:]
        args["id"] = p_id
        args["text"] = p_text
        if let v = p_revision { args["revision"] = v }
        let answer = await omxIntentAsk("write_note", omxActionArgs(args))
        omxIntentKeep("write_note", answer)
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }
}

struct UpdateNoteIntent: AppIntent {
    static var title: LocalizedStringResource = "Rename or change a note's icon"
    static var description = IntentDescription("Gives a note a new title or emoji icon.")
    static var openAppWhenRun: Bool = false
    @Parameter(title: "Number", description: "The note's number") var p_id: Int
    @Parameter(title: "Title", description: "The new title") var p_title: String?
    @Parameter(title: "Icon", description: "An emoji for the note's icon") var p_icon: String?

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        var args: [String: Any] = [:]
        args["id"] = p_id
        if let v = p_title { args["title"] = v }
        if let v = p_icon { args["icon"] = v }
        let answer = await omxIntentAsk("update_note", omxActionArgs(args))
        omxIntentKeep("update_note", answer)
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }
}

struct MoveNoteIntent: AppIntent {
    static var title: LocalizedStringResource = "Move note"
    static var description = IntentDescription("Files a note in a notebook, or back in the Inbox.")
    static var openAppWhenRun: Bool = false
    @Parameter(title: "Number", description: "The note's number") var p_id: Int
    @Parameter(title: "Notebook", description: "The notebook's number (0 or not given: the Inbox)") var p_notebook: Int?

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        var args: [String: Any] = [:]
        args["id"] = p_id
        if let v = p_notebook { args["notebook"] = v }
        let answer = await omxIntentAsk("move_note", omxActionArgs(args))
        omxIntentKeep("move_note", answer)
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }
}

struct DeleteNoteIntent: AppIntent {
    static var title: LocalizedStringResource = "Delete note"
    static var description = IntentDescription("Deletes a note for good. The title must be given exactly as a check; secure notes are refused.")
    static var openAppWhenRun: Bool = false
    @Parameter(title: "Number", description: "The note's number") var p_id: Int
    @Parameter(title: "Title", description: "The note's exact title, as a check") var p_title: String

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        var args: [String: Any] = [:]
        args["id"] = p_id
        args["title"] = p_title
        let answer = await omxIntentAsk("delete_note", omxActionArgs(args))
        omxIntentKeep("delete_note", answer)
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }
}

struct OmxAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AddNoteIntent(), phrases: ["Add a note in \(.applicationName)"], shortTitle: "Add note", systemImageName: "note.text.badge.plus")
        AppShortcut(intent: AppendToNoteIntent(), phrases: ["Append to a note in \(.applicationName)"], shortTitle: "Append to note", systemImageName: "text.append")
        AppShortcut(intent: SearchNotesIntent(), phrases: ["Search notes in \(.applicationName)"], shortTitle: "Search notes", systemImageName: "magnifyingglass")
        AppShortcut(intent: OpenNoteIntent(), phrases: ["Open a note in \(.applicationName)"], shortTitle: "Open note", systemImageName: "doc.text")
        AppShortcut(intent: NewNoteIntent(), phrases: ["Make a new note in \(.applicationName)"], shortTitle: "New note", systemImageName: "square.and.pencil")
    }
}

/// How omx_intent_run performs each intent in-process, as the system would (a check's path without Shortcuts).
func omxIntentsRegister() {
    omxIntentRunners["add_note"] = { json in
        let a = omxArgsFrom(json)
        let i = AddNoteIntent()
        i.p_title = (a["title"] as? String) ?? ""
        i.p_text = a["text"] as? String
        _ = a.count
        _ = try? await i.perform()
        return omxIntentLast("add_note")
    }
    omxIntentRunners["add_note_from_text"] = { json in
        let a = omxArgsFrom(json)
        let i = AddNoteFromTextIntent()
        i.p_text = (a["text"] as? String) ?? ""
        _ = a.count
        _ = try? await i.perform()
        return omxIntentLast("add_note_from_text")
    }
    omxIntentRunners["append_to_note"] = { json in
        let a = omxArgsFrom(json)
        let i = AppendToNoteIntent()
        i.p_note = (a["note"] as? String) ?? ""
        i.p_text = (a["text"] as? String) ?? ""
        _ = a.count
        _ = try? await i.perform()
        return omxIntentLast("append_to_note")
    }
    omxIntentRunners["search_notes"] = { json in
        let a = omxArgsFrom(json)
        let i = SearchNotesIntent()
        i.p_query = (a["query"] as? String) ?? ""
        i.p_limit = (a["limit"] as? NSNumber)?.intValue
        _ = a.count
        _ = try? await i.perform()
        return omxIntentLast("search_notes")
    }
    omxIntentRunners["open_note"] = { json in
        let a = omxArgsFrom(json)
        let i = OpenNoteIntent()
        i.p_title = a["title"] as? String
        i.p_id = (a["id"] as? NSNumber)?.intValue
        i.p_item = a["item"] as? String
        _ = a.count
        _ = try? await i.perform()
        return omxIntentLast("open_note")
    }
    omxIntentRunners["new_note"] = { json in
        let a = omxArgsFrom(json)
        let i = NewNoteIntent()
        _ = a.count
        _ = try? await i.perform()
        return omxIntentLast("new_note")
    }
    omxIntentRunners["translate_text"] = { json in
        let a = omxArgsFrom(json)
        let i = TranslateTextIntent()
        i.p_text = (a["text"] as? String) ?? ""
        i.p_to = (a["to"] as? String) ?? ""
        i.p_from_language = a["from_language"] as? String
        _ = a.count
        _ = try? await i.perform()
        return omxIntentLast("translate_text")
    }
    omxIntentRunners["status"] = { json in
        let a = omxArgsFrom(json)
        let i = StatusIntent()
        _ = a.count
        _ = try? await i.perform()
        return omxIntentLast("status")
    }
    omxIntentRunners["list_notebooks"] = { json in
        let a = omxArgsFrom(json)
        let i = ListNotebooksIntent()
        _ = a.count
        _ = try? await i.perform()
        return omxIntentLast("list_notebooks")
    }
    omxIntentRunners["create_notebook"] = { json in
        let a = omxArgsFrom(json)
        let i = CreateNotebookIntent()
        i.p_name = (a["name"] as? String) ?? ""
        i.p_section = a["section"] as? String
        _ = a.count
        _ = try? await i.perform()
        return omxIntentLast("create_notebook")
    }
    omxIntentRunners["list_notes"] = { json in
        let a = omxArgsFrom(json)
        let i = ListNotesIntent()
        i.p_notebook = (a["notebook"] as? NSNumber)?.intValue
        i.p_limit = (a["limit"] as? NSNumber)?.intValue
        i.p_offset = (a["offset"] as? NSNumber)?.intValue
        _ = a.count
        _ = try? await i.perform()
        return omxIntentLast("list_notes")
    }
    omxIntentRunners["read_note"] = { json in
        let a = omxArgsFrom(json)
        let i = ReadNoteIntent()
        i.p_id = (a["id"] as? NSNumber)?.intValue
        i.p_note = a["note"] as? String
        _ = a.count
        _ = try? await i.perform()
        return omxIntentLast("read_note")
    }
    omxIntentRunners["write_note"] = { json in
        let a = omxArgsFrom(json)
        let i = WriteNoteIntent()
        i.p_id = ((a["id"] as? NSNumber)?.intValue) ?? 0
        i.p_text = (a["text"] as? String) ?? ""
        i.p_revision = (a["revision"] as? NSNumber)?.intValue
        _ = a.count
        _ = try? await i.perform()
        return omxIntentLast("write_note")
    }
    omxIntentRunners["update_note"] = { json in
        let a = omxArgsFrom(json)
        let i = UpdateNoteIntent()
        i.p_id = ((a["id"] as? NSNumber)?.intValue) ?? 0
        i.p_title = a["title"] as? String
        i.p_icon = a["icon"] as? String
        _ = a.count
        _ = try? await i.perform()
        return omxIntentLast("update_note")
    }
    omxIntentRunners["move_note"] = { json in
        let a = omxArgsFrom(json)
        let i = MoveNoteIntent()
        i.p_id = ((a["id"] as? NSNumber)?.intValue) ?? 0
        i.p_notebook = (a["notebook"] as? NSNumber)?.intValue
        _ = a.count
        _ = try? await i.perform()
        return omxIntentLast("move_note")
    }
    omxIntentRunners["delete_note"] = { json in
        let a = omxArgsFrom(json)
        let i = DeleteNoteIntent()
        i.p_id = ((a["id"] as? NSNumber)?.intValue) ?? 0
        i.p_title = (a["title"] as? String) ?? ""
        _ = a.count
        _ = try? await i.perform()
        return omxIntentLast("delete_note")
    }
}

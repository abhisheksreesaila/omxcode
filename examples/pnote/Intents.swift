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
}

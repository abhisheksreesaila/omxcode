// swiftdemo's App Intents (goal 83 M4): "Add note" and "Search notes" for Shortcuts, Spotlight and Siri. Each perform()
// asks the Mojo app through the bridge's inbox (bridge/swift/AppleIntents.swift: omxIntentAsk) and returns its answer;
// examples/swiftdemo/app.mojo answers "add" and "search" in update(). An app borrowing this copies the file, renames the
// intents and kinds, and lists the file in examples/<app>/swift after `intents`.
import AppIntents

struct AddNoteIntent: AppIntent {
    static var title: LocalizedStringResource = "Add note"
    static var description = IntentDescription("Adds a note to Swift demo.")
    @Parameter(title: "Text") var text: String

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let answer = await omxIntentAsk("add", text)
        omxIntentLast["add"] = answer
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }
}

struct SearchNotesIntent: AppIntent {
    static var title: LocalizedStringResource = "Search notes"
    static var description = IntentDescription("Finds Swift demo's notes containing a word.")
    @Parameter(title: "Words") var query: String

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let answer = await omxIntentAsk("search", query)
        omxIntentLast["search"] = answer
        return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
    }
}

struct SwiftDemoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AddNoteIntent(), phrases: ["Add a note in \(.applicationName)"], shortTitle: "Add note", systemImageName: "note.text.badge.plus")
        AppShortcut(intent: SearchNotesIntent(), phrases: ["Search notes in \(.applicationName)"], shortTitle: "Search notes", systemImageName: "magnifyingglass")
    }
}

/// How omx_intent_run performs each intent in-process, as the system would (the check's path without Shortcuts).
func omxIntentsRegister() {
    omxIntentRunners["add"] = { text in
        let i = AddNoteIntent(); i.text = text
        _ = try? await i.perform()
        return omxIntentLast["add"] ?? ""  // (an IntentResult's value can't be read back: perform() keeps its answer)
    }
    omxIntentRunners["search"] = { text in
        let i = SearchNotesIntent(); i.query = text
        _ = try? await i.perform()
        return omxIntentLast["search"] ?? ""
    }
}

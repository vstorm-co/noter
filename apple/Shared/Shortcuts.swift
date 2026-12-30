import AppIntents
import NoterCore

// What Siri, Spotlight and the Shortcuts app can do with the notes. The system reads these texts without starting Noter,
// so they are plain literals and follow the language of the app from its next start.

/// Said by Siri or shown by the Shortcuts app.
nonisolated enum ShortcutProblem: Error, CustomLocalizedStringResourceConvertible {
    case noFolder, noText, noNote
    case failed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noFolder: "Choose a notes folder in Noter first."
        case .noText: "There is no text to save."
        case .noNote: "This note is not here any more."
        case .failed(let reason): "\(reason)"
        }
    }
}

extension NotesModel {
    /// The notes as they are now. A shortcut may start the app without its window or wake it after hours.
    func forShortcut() async throws -> NotesModel {
        await prepare()
        guard vault != nil else { throw ShortcutProblem.noFolder }
        await refresh()
        return self
    }

    /// The same words as in quick add, "tomorrow 15:00" among them. Returns what was understood.
    func addTask(saying text: String, today: String = Day.iso()) async throws -> QuickTask {
        guard let task = QuickTask.read(text, today: today) else { throw ShortcutProblem.noText }
        guard await add(task) else { throw failure }
        return task
    }

    func makeNote(titled title: String, text: String) async throws -> NoteSummary {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let path = await newNote(in: "", title: title.isEmpty ? tr("Untitled") : title, text: text.isEmpty ? "" : text + "\n") else { throw failure }
        return try note(at: path)
    }

    func add(_ text: String, toNoteAt path: String) async throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ShortcutProblem.noText }
        _ = try note(at: path)
        guard await change(path, { note in note + (note.isEmpty || note.hasSuffix("\n") ? "" : "\n") + text + "\n" }) else { throw failure }
    }

    func note(at path: String) throws -> NoteSummary {
        guard let note = allNotes.first(where: { $0.path == path }) else { throw ShortcutProblem.noNote }
        return note
    }

    func dueToday(_ today: String = Day.iso()) -> [String] { tasks.filter { ($0.task.due ?? today) <= today }.map(\.task.text) }

    /// What the app would show in its window.
    private var failure: ShortcutProblem { .failed(message ?? tr("It could not be saved.")) }
}

nonisolated struct NoteEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Note"
    static let defaultQuery = NoteQuery()
    /// The path in the folder. A shortcut with a note that was renamed later asks for it again.
    let id: String
    let title: String

    init(_ note: NoteSummary) { (id, title) = (note.path, note.title) }

    var displayRepresentation: DisplayRepresentation {
        let folder = id.split(separator: "/").dropLast().joined(separator: " / ")
        return folder.isEmpty ? DisplayRepresentation(title: "\(title)") : DisplayRepresentation(title: "\(title)", subtitle: "\(folder)")
    }
}

struct NoteQuery: EntityStringQuery {
    @Dependency private var model: NotesModel

    @MainActor func entities(for ids: [String]) async throws -> [NoteEntity] {
        let notes = try await model.forShortcut().allNotes
        return ids.compactMap { id in notes.first { $0.path == id } }.map(NoteEntity.init)
    }

    @MainActor func entities(matching text: String) async throws -> [NoteEntity] {
        try await model.forShortcut().search(text).filter { !$0.board }.map(NoteEntity.init)
    }

    /// The core lists the newest first.
    @MainActor func suggestedEntities() async throws -> [NoteEntity] { try await model.forShortcut().allNotes.prefix(20).map(NoteEntity.init) }
}

struct AddTaskIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "Add a task"
    nonisolated static let description = IntentDescription("Adds a task to Noter. A day and an hour can be a part of its text, such as “tomorrow 15:00”.")
    @Parameter(title: "Task", requestValueDialog: "What should be done?") var text: String
    @Dependency private var model: NotesModel

    nonisolated static var parameterSummary: some ParameterSummary { Summary("Add the task \(\.$text)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let task = try await model.forShortcut().addTask(saying: text)
        return .result(dialog: "\(task.text), \(Day.label(task.due, time: task.time))")
    }
}

struct NewNoteIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "Create a note"
    nonisolated static let description = IntentDescription("Creates a note without opening Noter.")
    @Parameter(title: "Title", requestValueDialog: "What should the note be called?") var name: String
    @Parameter(title: "Text", default: "", inputOptions: String.IntentInputOptions(multiline: true)) var text: String
    @Dependency private var model: NotesModel

    nonisolated static var parameterSummary: some ParameterSummary { Summary("Create the note \(\.$name) with \(\.$text)") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<NoteEntity> {
        .result(value: NoteEntity(try await model.forShortcut().makeNote(titled: name, text: text)))
    }
}

struct AddToNoteIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "Add to a note"
    nonisolated static let description = IntentDescription("Writes text at the end of a note.")
    @Parameter(title: "Text", inputOptions: String.IntentInputOptions(multiline: true), requestValueDialog: "What should be added?") var text: String
    @Parameter(title: "Note") var note: NoteEntity
    @Dependency private var model: NotesModel

    nonisolated static var parameterSummary: some ParameterSummary { Summary("Add \(\.$text) to \(\.$note)") }

    @MainActor func perform() async throws -> some IntentResult {
        try await model.forShortcut().add(text, toNoteAt: note.id)
        return .result()
    }
}

struct ReadNoteIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "Get the text of a note"
    nonisolated static let description = IntentDescription("Gives the Markdown of a note to the next step of a shortcut.")
    @Parameter(title: "Note") var note: NoteEntity
    @Dependency private var model: NotesModel

    nonisolated static var parameterSummary: some ParameterSummary { Summary("Get the text of \(\.$note)") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let model = try await model.forShortcut()
        let path = try model.note(at: note.id).path
        return .result(value: try await model.run(.reading(path)) { try $0.read(path: path) })
    }
}

struct OpenNoteIntent: OpenIntent {
    nonisolated static let title: LocalizedStringResource = "Open a note"
    nonisolated static let openAppWhenRun = true
    @Parameter(title: "Note") var target: NoteEntity
    @Dependency private var model: NotesModel

    nonisolated static var parameterSummary: some ParameterSummary { Summary("Open \(\.$target)") }

    @MainActor func perform() async throws -> some IntentResult {
        let model = try await model.forShortcut()
        await model.present(try model.note(at: target.id).path)
        return .result()
    }
}

struct TodayIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "Get today’s tasks"
    nonisolated static let description = IntentDescription("Lists what is due today and what is late.")
    @Dependency private var model: NotesModel

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[String]> & ProvidesDialog {
        let due = try await model.forShortcut().dueToday()
        return .result(value: due, dialog: due.isEmpty ? "Nothing is due today." : "\(due.formatted(.list(type: .and).locale(Language.current.locale)))")
    }
}

nonisolated struct NoterShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AddTaskIntent(), phrases: ["Add a task in \(.applicationName)", "New \(.applicationName) task"], shortTitle: "Add a task", systemImageName: "checkmark.circle")
        AppShortcut(intent: NewNoteIntent(), phrases: ["Create a note in \(.applicationName)", "New \(.applicationName) note"], shortTitle: "Create a note", systemImageName: "square.and.pencil")
        AppShortcut(intent: TodayIntent(), phrases: ["What is due today in \(.applicationName)", "Today in \(.applicationName)"], shortTitle: "Get today’s tasks", systemImageName: "sun.max")
        AppShortcut(intent: OpenNoteIntent(), phrases: ["Open a note in \(.applicationName)"], shortTitle: "Open a note", systemImageName: "doc.text")
    }
}

import Foundation

/// The folder that the app shares with its extensions. They never open the notes: the folder of the notes may be one that iOS lets
/// only the app use, and every change has to go through the core. So the app leaves a `Snapshot` here, and they leave an `Inbox`.
nonisolated struct AppGroup: Sendable {
    let folder: URL
    var inbox: Inbox { Inbox(folder: folder.appending(path: "Inbox", directoryHint: .isDirectory)) }
    private var file: URL { folder.appending(path: "snapshot.json") }

    /// Nil when Noter was signed without the App Group.
    static let shared = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.co.vstorm.noter").map(AppGroup.init)

    /// Nil before a folder of notes was opened.
    func snapshot() -> Snapshot? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) } }

    /// Whether it differs from the last one.
    func write(_ snapshot: Snapshot) throws -> Bool {
        guard snapshot != self.snapshot() else { return false }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
        return true
    }

    /// An extension has settings of its own, so it takes the language from the app.
    func useLanguage() { if let language = snapshot()?.language { UserDefaults.standard.set(language, forKey: Language.key) } }
}

/// Tasks of a day in a widget.
nonisolated extension AppGroup {
    struct Row: Equatable, Identifiable {
        let task: Snapshot.Task
        /// Completed in the widget. The note has it after the app was opened.
        let done: Bool
        var id: String { task.id }
    }

    /// What is due on `day` or before.
    func rows(on day: String) -> [Row] {
        guard let snapshot = snapshot() else { return [] }
        let waiting = inbox.items()
        return snapshot.tasks.filter { $0.due <= day }.map { task in Row(task: task, done: waiting.contains { $0.completes(task, in: snapshot.vault) }) }
    }

    /// Completes a task, or takes that back while it has not reached the note.
    func toggle(_ id: String) throws {
        guard let snapshot = snapshot(), let task = snapshot.tasks.first(where: { $0.id == id }) else { return }
        if let waiting = inbox.items().first(where: { $0.completes(task, in: snapshot.vault) }) { return try inbox.remove(waiting) }
        try inbox.put(InboxItem(action: .complete(.init(vault: snapshot.vault, path: task.path, line: task.line, source: task.source, text: task.text))))
    }
}

/// What the extensions show. The notes themselves stay where they are.
nonisolated struct Snapshot: Codable, Equatable, Sendable {
    struct Note: Codable, Equatable, Hashable, Sendable {
        let path: String
        let title: String
    }

    /// An open task with a date.
    struct Task: Codable, Equatable, Identifiable, Sendable {
        let path: String
        let note: String
        let line: Int
        /// The whole line, by which the task is found again.
        let source: String
        let text: String
        let due: String
        let time: String?
        var id: String { "\(path)|\(line)|\(source)" }
    }

    /// The folder it was made from. The user may choose another one before the inbox is filed.
    let vault: String
    let language: String
    /// The newest first.
    let notes: [Note]
    /// Until the end of the next week, in the order of Today.
    let tasks: [Task]
}

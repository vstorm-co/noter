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

/// What the extensions show. The notes themselves stay where they are.
nonisolated struct Snapshot: Codable, Equatable, Sendable {
    struct Note: Codable, Equatable, Hashable, Sendable {
        let path: String
        let title: String
    }

    /// The folder it was made from. The user may choose another one before the inbox is filed.
    let vault: String
    let language: String
    /// The newest first.
    let notes: [Note]
}

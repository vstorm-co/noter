import Foundation

/// Something that an extension wants in the notes.
nonisolated struct InboxItem: Codable, Equatable, Identifiable, Sendable {
    enum Action: Codable, Equatable, Sendable { case share(Share), complete(Completion) }

    struct Share: Codable, Equatable, Sendable {
        var title: String
        var text: String
        /// Names of files next to the item.
        var pictures: [String] = []
        /// The end of this note. Otherwise it becomes a note of its own.
        var note: String?
        var vault: String?
    }

    struct Completion: Codable, Equatable, Sendable {
        let vault: String
        let path: String
        let line: Int
        let source: String
        let text: String
    }

    var id = UUID()
    var made = Date.now
    var action: Action

    func completes(_ task: Snapshot.Task, in vault: String) -> Bool {
        guard case .complete(let one) = action else { return false }
        return one.vault == vault && one.path == task.path && one.line == task.line && one.source == task.source
    }
}

/// Things wait here until the app puts them into the notes through the core. Each one is a folder that appears at once when it is
/// complete, and it stays until it is in the notes.
nonisolated struct Inbox: Sendable {
    let folder: URL

    func put(_ item: InboxItem, files: [URL] = []) throws {
        let draft = folder.appending(path: ".\(item.id.uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: draft, withIntermediateDirectories: true)
        do {
            for file in files { try FileManager.default.copyItem(at: file, to: draft.appending(path: file.lastPathComponent)) }
            try JSONEncoder().encode(item).write(to: draft.appending(path: Self.details))
            try FileManager.default.moveItem(at: draft, to: place(of: item.id))
        } catch {
            try? FileManager.default.removeItem(at: draft)
            throw error
        }
    }

    /// The oldest first.
    func items() -> [InboxItem] {
        content(.skipsHiddenFiles).compactMap { try? JSONDecoder().decode(InboxItem.self, from: Data(contentsOf: $0.appending(path: Self.details))) }.sorted { $0.made < $1.made }
    }

    func file(_ name: String, of item: InboxItem) -> URL { place(of: item.id).appending(path: name) }

    /// Remembers what is already in the notes, so that the next try does not add it twice.
    func update(_ item: InboxItem) throws { try JSONEncoder().encode(item).write(to: file(Self.details, of: item), options: .atomic) }

    func remove(_ item: InboxItem) throws { try FileManager.default.removeItem(at: place(of: item.id)) }

    /// An extension can be ended in the middle of `put`. Nobody was told that this was saved.
    func removeLeftovers(before time: Date = .now.addingTimeInterval(-86_400)) {
        for draft in content([]) where draft.lastPathComponent.hasPrefix(".") {
            if let made = try? draft.resourceValues(forKeys: [.creationDateKey]).creationDate, made < time { try? FileManager.default.removeItem(at: draft) }
        }
    }

    private static let details = "item.json"
    private func place(of id: UUID) -> URL { folder.appending(path: id.uuidString, directoryHint: .isDirectory) }
    private func content(_ options: FileManager.DirectoryEnumerationOptions) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey], options: options)) ?? []
    }
}

/// Text for a note from what another app shares.
nonisolated enum SharedText {
    /// `name` is what the app says about it, for a web page its title.
    static func compose(name: String?, texts: [String], links: [URL]) -> (title: String, text: String) {
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var parts = texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        // Many apps say the same text twice, or put the link into it too.
        if parts.isEmpty, links.isEmpty, !name.isEmpty { parts = [name] }
        for link in links where !parts.contains(where: { $0.contains(link.absoluteString) }) {
            let label = firstLine(name).replacing(#/[\[\]]/#, with: "")
            parts.append(label.isEmpty || label == link.absoluteString ? link.absoluteString : "[\(label)](\(link.absoluteString.replacing(")", with: "%29")))")
        }
        let first = name.isEmpty ? parts.first ?? "" : name
        return (String(firstLine(first).prefix(80)), parts.joined(separator: "\n\n"))
    }

    private static func firstLine(_ text: String) -> String { text.split(whereSeparator: \.isNewline).first.map(String.init) ?? "" }
}

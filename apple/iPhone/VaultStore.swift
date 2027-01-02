import Foundation

/// Remembers which folder holds the notes. A folder chosen in the Files app can be opened again only through its bookmark.
/// Each folder keeps its own index and history, named by an id, because the path of the app changes with every update.
final class VaultStore {
    struct Opened {
        let url: URL
        let data: String
        fileprivate let record: Record
        /// Access has to be given back to the system.
        fileprivate let borrowed: Bool
    }

    fileprivate struct Record: Codable {
        let id: UUID
        var name: String
        /// Missing for a folder in the documents of Noter, which needs only its name.
        var bookmark: Data?
        /// The folder of Noter in iCloud Drive. Its path is asked for each time.
        var cloud: Bool?
    }

    enum Problem: Error { case notAllowed, noCloud }
    enum Place { case phone, cloud, elsewhere }

    private static let key = "notesFolders"
    private let defaults: UserDefaults
    private let documents: URL
    private let support: URL
    /// The container of Noter in iCloud Drive, nil when iCloud is off. The system may take seconds to answer.
    private let container: @Sendable () -> URL?
    /// The folder that iOS lets Noter use until it is given back.
    private var held: URL?
    /// The last one is the open one.
    private var records: [Record]

    init(defaults: UserDefaults = .standard, documents: URL = .documentsDirectory, support: URL = .applicationSupportDirectory,
         container: @escaping @Sendable () -> URL? = { FileManager.default.url(forUbiquityContainerIdentifier: nil) }) {
        (self.defaults, self.documents, self.support, self.container) = (defaults, documents, support, container)
        records = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Record].self, from: $0) } ?? []
    }

    var name: String { records.last?.name ?? "" }
    var place: Place {
        guard let last = records.last else { return .phone }
        return last.cloud == true ? .cloud : last.bookmark == nil ? .phone : .elsewhere
    }

    /// A folder on this iPhone. One that is there already is opened as it is.
    func create(_ name: String) throws -> Opened {
        let folder = documents.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try choose(folder)
    }

    /// The folder that iCloud Drive shows under the name of Noter, the same on every device.
    func openCloud() async throws -> Opened {
        let container = container
        guard let root = await Task.detached(operation: { container() }).value else { throw Problem.noCloud }
        let folder = root.appending(path: "Documents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var record = records.first { $0.cloud == true } ?? Record(id: UUID(), name: "")
        (record.name, record.cloud) = ("iCloud Drive › Noter", true)
        return try opened(folder, record)
    }

    /// Gets access to a folder that the user picked.
    func choose(_ url: URL) throws -> Opened {
        let name = url.lastPathComponent
        if Self.path(url.deletingLastPathComponent()) == Self.path(documents) {
            return try opened(url, records.first { $0.bookmark == nil && $0.cloud != true && $0.name == name } ?? Record(id: UUID(), name: name))
        }
        // The picker gives access only for now; the bookmark brings it back after a restart.
        let borrowed = try borrow(url)
        do {
            let known = records.first { record in Self.resolve(record.bookmark).map(Self.path) == Self.path(url) }
            return try opened(url, Record(id: known?.id ?? UUID(), name: name, bookmark: try url.bookmarkData()), borrowed: borrowed)
        } catch {
            if borrowed { url.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    /// Finds the last folder again. Nil when there is none.
    func reopen() async throws -> Opened? {
        guard var record = records.last else { return nil }
        if record.cloud == true { return try await openCloud() }
        guard let bookmark = record.bookmark else {
            let folder = documents.appending(path: record.name, directoryHint: .isDirectory)
            guard FileManager.default.fileExists(atPath: Self.path(folder)) else { throw CocoaError(.fileNoSuchFile) }
            return try opened(folder, record)
        }
        var isStale = false
        let url = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isStale)
        let borrowed = try borrow(url)
        // The folder was moved or renamed: the old bookmark may stop working.
        if isStale, let fresh = try? url.bookmarkData() { record.bookmark = fresh }
        record.name = url.lastPathComponent
        return try opened(url, record, borrowed: borrowed)
    }

    /// Asks the system for access. Whether it has to be given back; a folder of Noter itself needs no permission.
    private func borrow(_ url: URL) throws -> Bool {
        if url.startAccessingSecurityScopedResource() { return true }
        guard FileManager.default.isReadableFile(atPath: Self.path(url)) else { throw Problem.notAllowed }
        return false
    }

    private func opened(_ url: URL, _ record: Record, borrowed: Bool = false) throws -> Opened {
        let data = support.appending(path: "Noter/\(record.id.uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        return Opened(url: url, data: Self.path(data), record: record, borrowed: borrowed)
    }

    /// The folder is open now, and it is the one to open next time.
    func keep(_ opened: Opened) {
        held?.stopAccessingSecurityScopedResource()
        held = opened.borrowed ? opened.url : nil
        records.removeAll { $0.id == opened.record.id }
        records.append(opened.record)
        save()
    }

    /// The folder could not be opened, so the one before it stays.
    func giveBack(_ opened: Opened) { if opened.borrowed { opened.url.stopAccessingSecurityScopedResource() } }

    private func save() {
        do { defaults.set(try JSONEncoder().encode(records), forKey: Self.key) } catch { assertionFailure("\(error)") }
    }

    private static func resolve(_ bookmark: Data?) -> URL? {
        var isStale = false
        return bookmark.flatMap { try? URL(resolvingBookmarkData: $0, bookmarkDataIsStale: &isStale) }
    }

    private static func path(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false) }
}

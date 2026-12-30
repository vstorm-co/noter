import Foundation
import NoterCore

/// What an action does with the files of the notes folder. Paths are the ones of the core.
nonisolated enum FileUse: Sendable {
    /// Only the index, or files that Noter alone uses.
    case none
    case reading(String)
    case writing([String])
    case moving(String, to: String, updating: [String])
}

/// A version of a note that a sync service set aside, because the note was changed on two devices.
nonisolated struct OtherVersion {
    /// The device that wrote it, when the service says so.
    let device: String?
    let text: () throws -> String
    /// Tells the service that nothing in it is needed any more.
    let resolve: () throws -> Void
}

nonisolated protocol VersionSource: Sendable {
    func unresolved(at file: URL) -> [OtherVersion]
}

nonisolated struct SystemVersions: VersionSource {
    func unresolved(at file: URL) -> [OtherVersion] {
        // Asking for the versions of every note takes far longer than reading this mark.
        guard (try? file.resourceValues(forKeys: [.ubiquitousItemHasUnresolvedConflictsKey]))?.ubiquitousItemHasUnresolvedConflicts == true else { return [] }
        return (NSFileVersion.unresolvedConflictVersionsOfItem(at: file) ?? []).map { version in
            OtherVersion(device: version.localizedNameOfSavingComputer, text: { try String(contentsOf: version.url, encoding: .utf8) }, resolve: { version.isResolved = true })
        }
    }
}

/// Lets a sync service and other apps finish with a file before Noter uses it, and tells about their changes.
/// The system calls back on its own queue, so nothing here belongs to the main actor.
nonisolated final class FileAccess: NSObject, NSFilePresenter, Sendable {
    let folder: URL
    /// Off for a folder that only this computer uses: the core notices changes without it.
    let coordinates: Bool
    let presentedItemOperationQueue = OperationQueue()
    private let versions: any VersionSource
    private let onChange: @MainActor @Sendable () -> Void
    @MainActor private var isPresenting = false
    private static let queue = OperationQueue()

    var presentedItemURL: URL? { folder }

    init(folder: URL, coordinates: Bool, versions: any VersionSource = SystemVersions(), onChange: @escaping @MainActor @Sendable () -> Void) {
        (self.folder, self.coordinates, self.versions, self.onChange) = (folder, coordinates, versions, onChange)
        presentedItemOperationQueue.maxConcurrentOperationCount = 1
    }

    /// The system keeps a presenter until `stop`, and one that stays while the app is suspended can block other apps.
    @MainActor func start() {
        guard coordinates, !isPresenting else { return }
        isPresenting = true
        NSFileCoordinator.addFilePresenter(self)
    }

    @MainActor func stop() {
        guard isPresenting else { return }
        isPresenting = false
        NSFileCoordinator.removeFilePresenter(self)
    }

    func file(_ path: String) -> URL { path.isEmpty ? folder : folder.appending(path: path) }

    /// Runs `work` away from the main thread, because it reads files and waits for locks.
    func perform<T: Sendable>(_ use: FileUse, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        let intents = coordinates ? intents(for: use) : []
        guard !intents.isEmpty else { return try await Task.detached(priority: .userInitiated) { try work() }.value }
        return try await withCheckedThrowingContinuation { done in
            NSFileCoordinator(filePresenter: self).coordinate(with: intents, queue: Self.queue) { error in
                done.resume(with: Result { if let error { throw error } else { try work() } })
            }
        }
    }

    private func intents(for use: FileUse) -> [NSFileAccessIntent] {
        switch use {
        case .none: []
        // Without this option the system waits until the file is downloaded, which never ends offline.
        // The core refuses a file without content, and a newer version is read when it arrives.
        case .reading(let path): [.readingIntent(with: file(path), options: .immediatelyAvailableMetadataOnly)]
        case .writing(let paths): paths.map { .writingIntent(with: file($0)) }
        case .moving(let path, let target, let updated):
            [.writingIntent(with: file(path), options: .forMoving), .writingIntent(with: file(target))] + updated.map { .writingIntent(with: file($0)) }
        }
    }

    // MARK: Files on other devices

    /// Asks for the content of files. Their arrival is a change like any other.
    func download(_ paths: [String]) async {
        await Task.detached(priority: .utility) { [self] in
            for path in paths {
                do {
                    try FileManager.default.startDownloadingUbiquitousItem(at: file(path))
                } catch {
                    // Services other than iCloud download a file when someone reads it.
                    NSFileCoordinator(filePresenter: self).coordinate(readingItemAt: file(path), error: nil) { _ = try? Data(contentsOf: $0) }
                }
            }
        }.value
    }

    /// Notes that have versions from other devices.
    func withOtherVersions(_ paths: [String]) async -> [String] {
        guard coordinates else { return [] }
        return await Task.detached(priority: .utility) { [self] in paths.filter { !versions.unresolved(at: file($0)).isEmpty } }.value
    }

    /// Merges the versions of a note one after another. Returns the first that needs the user, or nil when all are in the note.
    func settle(_ path: String, in core: Noter) async throws -> SaveConflict? {
        try await perform(.writing([path])) { [self] in
            for version in versions.unresolved(at: file(path)) {
                let text = try version.text()
                if case .conflict(let onDisk, let chunks) = try core.mergeVersion(path: path, other: text) {
                    return SaveConflict(onDisk: onDisk, chunks: chunks, other: .init(text: text, device: version.device))
                }
                try version.resolve()
            }
            return nil
        }
    }

    /// The user has decided what stays from this version.
    func resolve(_ path: String, _ text: String) async throws {
        try await perform(.writing([path])) { [self] in
            for version in versions.unresolved(at: file(path)) where try version.text() == text { try version.resolve() }
        }
    }

    // MARK: NSFilePresenter

    private func changed() { Task { @MainActor [onChange] in onChange() } }

    func presentedSubitemDidAppear(at url: URL) { changed() }
    func presentedSubitemDidChange(at url: URL) { changed() }
    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { changed() }
    func presentedSubitem(at url: URL, didGain version: NSFileVersion) { changed() }
    func presentedSubitem(at url: URL, didResolve version: NSFileVersion) { changed() }
    func accommodatePresentedSubitemDeletion(at url: URL) async throws { changed() }
}

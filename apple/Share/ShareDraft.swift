import ImageIO
import Observation
import UIKit
import UniformTypeIdentifiers

/// What is being shared, until it is in the inbox.
@Observable
final class ShareDraft {
    struct Picture: Identifiable {
        let file: URL
        let preview: UIImage?
        var id: URL { file }
    }

    var title = ""
    var text = ""
    /// Nil for a new note.
    var note: Snapshot.Note?
    private(set) var pictures: [Picture] = []
    private(set) var isLoading = true
    private(set) var problem: String?
    let snapshot: Snapshot?

    @ObservationIgnored private let group: AppGroup?
    @ObservationIgnored private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)

    init(group: AppGroup?) {
        (self.group, snapshot) = (group, group?.snapshot())
        if group == nil { problem = tr("This copy of Noter is not signed for sharing between apps.") }
    }

    var canSave: Bool { !isLoading && group != nil && !(pictures.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }

    func load(_ items: [NSExtensionItem]) async {
        var (texts, links): ([String], [URL]) = ([], [])
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            do {
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    let file = try await copy(provider)
                    // The whole photo could take more memory than an extension may use.
                    pictures.append(Picture(file: file, preview: await Self.preview(of: file)))
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let link = try await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL { links.append(link) }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let text = try await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String { texts.append(text) }
                }
            } catch { problem = tr("A part could not be read: \(error.localizedDescription)") }
        }
        let name = items.lazy.compactMap { $0.attributedContentText?.string ?? $0.attributedTitle?.string }.first
        (title, text) = SharedText.compose(name: name, texts: texts, links: links)
        isLoading = false
    }

    /// Returns whether it is safe in the inbox.
    func save() -> Bool {
        guard let group else { return false }
        let share = InboxItem.Share(title: title, text: text, pictures: pictures.map(\.file.lastPathComponent), note: note?.path, vault: snapshot?.vault)
        do {
            try group.inbox.put(InboxItem(action: .share(share)), files: pictures.map(\.file))
            return true
        } catch {
            problem = tr("It could not be saved: \(error.localizedDescription)")
            return false
        }
    }

    func clean() { try? FileManager.default.removeItem(at: folder) }

    /// The file of the other app is there only until the callback ends.
    private func copy(_ provider: NSItemProvider) async throws -> URL {
        let (folder, name) = (folder, provider.suggestedName)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { file, error in
                continuation.resume(with: Result {
                    guard let file else { throw error ?? CocoaError(.fileReadUnknown) }
                    let type = file.pathExtension.isEmpty ? "jpg" : file.pathExtension
                    let base = name.map { ($0 as NSString).deletingPathExtension } ?? file.deletingPathExtension().lastPathComponent
                    var target = folder.appending(path: "\(base.replacing("/", with: "-")).\(type)")
                    // Two photos may have one name.
                    if FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) { target = folder.appending(path: "\(UUID().uuidString).\(type)") }
                    try FileManager.default.copyItem(at: file, to: target)
                    return target
                })
            }
        }
    }

    @concurrent private nonisolated static func preview(of file: URL) async -> UIImage? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 360] as CFDictionary
        return CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options) }.map(UIImage.init)
    }
}

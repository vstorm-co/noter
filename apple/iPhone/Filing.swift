import ImageIO
import NoterCore
import UIKit
import UniformTypeIdentifiers
import WidgetKit

/// Puts what the extensions left into the notes, through the same calls as writing in the app.
extension PhoneModel {
    /// Something that cannot be saved now stays in the inbox for the next time.
    func fileInbox() async {
        guard let group, vault != nil, !isFiling else { return }
        isFiling = true
        defer { isFiling = false }
        group.inbox.removeLeftovers()
        var titles: [String] = []
        let items = group.inbox.items()
        for item in items {
            switch item.action {
            case .share(let share):
                guard let path = await file(share, item, in: group.inbox) else { continue }
                titles.append(Self.title(of: path))
            case .complete(let task): guard await complete(task, on: Day.iso(item.made)) else { continue }
            }
            do { try group.inbox.remove(item) } catch { report(error) }
        }
        if !items.isEmpty { await publish() }
        if !titles.isEmpty { message = tr("Added from other apps: \(titles.formatted(.list(type: .and).locale(Language.current.locale)))") }
    }

    /// Whether nothing is left to do.
    private func complete(_ wish: InboxItem.Completion, on day: String) async -> Bool {
        // The user opened another folder. This one may come back.
        guard wish.vault == vaultID, !waiting.contains(wish.path) else { return false }
        let same = tasks.filter { $0.path == wish.path && $0.task.source == wish.source }
        // Lines above it may have been added since.
        guard let task = same.first(where: { Int($0.task.line) == wish.line }) ?? same.first else {
            message = tr("“\(wish.text)” was changed on another device, so the widget did not complete it.")
            return true
        }
        return await complete(task, today: day) != nil
    }

    /// Returns the note it is in now.
    private func file(_ share: InboxItem.Share, _ item: InboxItem, in inbox: Inbox) async -> String? {
        var share = share
        // The note may be in another folder of notes, renamed or gone. What was shared matters more than its place.
        let note = share.note.flatMap { path in share.vault == vaultID && notes.contains { $0.path == path } ? path : nil }
        // It is added when the note has arrived.
        if let note, waiting.contains(note) { return nil }
        while let name = share.pictures.first {
            let picture: NewPicture
            do { picture = try await Self.picture(at: inbox.file(name, of: item)) } catch { report(error); return nil }
            guard let line = await addAttachment(picture.name, picture.data) else { return nil }
            share.text += (share.text.isEmpty ? "" : "\n") + line
            share.pictures.removeFirst()
            do { try inbox.update(InboxItem(id: item.id, made: item.made, action: .share(share))) } catch { report(error); return nil }
        }
        let text = share.text + "\n"
        if let note { return await change(note, { $0 + ($0.isEmpty || $0.hasSuffix("\n") ? "" : "\n") + text }) ? note : nil }
        // A name without a letter could not be the name of a file.
        let title = share.title.contains { $0.isLetter || $0.isNumber } ? share.title : tr("Shared note")
        return await newNote(in: "", title: title, text: text)
    }

    /// Photos of an iPhone are HEIC, which not every app that opens the notes can show.
    @concurrent private nonisolated static func picture(at file: URL) async throws -> NewPicture {
        guard ["heic", "heif"].contains(file.pathExtension.lowercased()) else { return NewPicture(name: file.lastPathComponent, data: try Data(contentsOf: file)) }
        let data = NSMutableData()
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let target = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { throw CocoaError(.fileReadCorruptFile) }
        CGImageDestinationAddImageFromSource(target, source, 0, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(target) else { throw CocoaError(.fileReadCorruptFile) }
        return NewPicture(name: file.deletingPathExtension().appendingPathExtension("jpg").lastPathComponent, data: data as Data)
    }

    /// Tells the extensions what the notes look like now.
    func publish() async {
        guard let group, let vaultID else { return }
        let snapshot = Snapshot(vault: vaultID, language: Language.current.rawValue, notes: allNotes.map { Snapshot.Note(path: $0.path, title: $0.title) }, tasks: tasks.compactMap { item in
            item.task.due.map { Snapshot.Task(path: item.path, note: item.title, line: Int(item.task.line), source: item.task.source, text: item.task.text, due: $0, time: item.task.time) }
        })
        // The widget shows the inbox too, so it is drawn again even when the notes are the same.
        do { if try await Task.detached(operation: { try group.write(snapshot) || !group.inbox.items().isEmpty }).value { WidgetCenter.shared.reloadAllTimelines() } } catch { report(error) }
    }

    /// The name of the folder for the index, which is an id of its own for each folder of notes.
    private var vaultID: String? { data?.lastPathComponent }
}

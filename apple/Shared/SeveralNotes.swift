import Foundation
import NoterCore

/// Actions on one or more notes at once. Each can be taken back as a whole from the message about it.
extension NotesModel {
    private static func folder(of path: String) -> String { path.lastIndex(of: "/").map { String(path[..<$0]) } ?? "" }

    func move(_ paths: [String], to folder: String) async {
        let all = paths.filter { Self.folder(of: $0) != folder }
        guard !all.isEmpty else { return }
        await saveNow()
        var (moved, left): ([(from: String, to: String)], [String]) = ([], [])
        for path in all {
            if let report = await relocate(path, to: folder) { moved.append((path, report.path)) } else { left.append(path) }
        }
        await reload()
        let name = folder.isEmpty ? tr("Main folder") : Self.title(of: folder)
        offer(moved.map(\.from), left: left, one: { tr("“\($0)” was moved to “\(name)”.") }, more: { tr("Moved to “\(name)”: \($0).") }) { model in
            await model.saveNow()
            for note in moved.reversed() { _ = await model.relocate(note.to, to: Self.folder(of: note.from)) }
            await model.reload()
        }
    }

    func delete(_ paths: [String]) async {
        await saveNow()
        var (deleted, left): ([TrashItem], [String]) = ([], [])
        for path in paths {
            guard let item = await attempt(.writing([path]), { try $0.delete(path: path) }) else { left.append(path); continue }
            deleted.append(item)
            if document?.path == path { document = nil }
            if board?.path == path { closeBoard() }
        }
        await reload()
        offer(deleted.map(\.originalPath), left: left, one: { tr("“\($0)” is in the Trash.") }, more: { tr("Moved to the Trash: \($0).") }) { model in
            for item in deleted { _ = await model.putBack(item) }
        }
    }

    func tag(_ paths: [String], with tag: String) async {
        let change = { [self] (paths: [String], on: Bool) async -> (changed: [String], left: [String]) in
            await saveNow()
            var (changed, left): ([String], [String]) = ([], [])
            for path in paths {
                switch await attempt(.writing([path]), { try $0.setTag(path: path, tag: tag, on: on) }) {
                case true?: changed.append(path)
                // The note had the tag before.
                case false?: break
                case nil: left.append(path)
                }
            }
            await reloadAll()
            return (changed, left)
        }
        let (changed, left) = await change(paths, true)
        offer(changed, left: left, one: { tr("“\($0)” has the tag “\(tag)” now.") }, more: { tr("Given the tag “\(tag)”: \($0).") }) { _ in _ = await change(changed, false) }
    }

    /// Tells what was done and what could not be. When nothing was done, the message about the problem stays.
    private func offer(_ done: [String], left: [String], one: (String) -> String, more: (Int) -> String, undo: @escaping (NotesModel) async -> Void) {
        guard let first = done.first else { return }
        let text = done.count == 1 ? one(Self.title(of: first)) : more(done.count)
        let problem = left.isEmpty ? "" : " " + tr("Left as they were: \(left.map(Self.title).joined(separator: ", ")).")
        offer(text + problem) { [weak self] in if let self { await undo(self) } }
    }

    // MARK: Addresses

    /// The address that opens this note from other apps.
    func address(of path: String) async -> String? { await attempt { $0.noteAddress(path: path) } }

    /// Opens what an address from another app means. It can only show a note, never change one.
    func open(address: String) async {
        await prepare()
        guard core != nil, let found = await attempt({ try $0.noteAt(address: address) }) else { return }
        if let found { await present(found) } else { message = tr("The link leads to a note that is not in this folder.") }
    }
}

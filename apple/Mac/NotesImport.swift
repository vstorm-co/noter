import Foundation
import NoterCore
import Observation
import SwiftUI

nonisolated struct NotesFolder: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    /// With the folders around it, such as `Work/Offers`.
    let path: String
    let notes: [String]
    /// Protected with a password, so that only Apple Notes can read them.
    let locked: Int

    /// Apple Notes does not mark this folder in any other way.
    var isTrash: Bool { ["Recently Deleted", "Ostatnio usunięte"].contains(path) }
}

/// Where notes come from. Replaced in tests.
nonisolated protocol NotesSource: Sendable {
    func folders() async throws -> [NotesFolder]
    /// Notes that cannot be read are missing in the answer. Attachments are put into `space`.
    func notes(_ ids: [String], space: URL) async throws -> [AppleNote]
}

nonisolated struct AppleNote: Decodable, Sendable {
    struct File: Decodable, Sendable { let name: String; let path: String }
    let id: String
    let title: String
    let html: String
    let created: Double
    let modified: Double
    var files: [File] = []
    /// Attachments that Apple Notes did not give.
    var lost = 0
}

nonisolated enum ImportProblem: LocalizedError, Equatable {
    case denied
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .denied: tr("Noter may not read Apple Notes. Allow it in System Settings › Privacy & Security › Automation.")
        case .failed(let detail): tr("Apple Notes could not be read: \(detail)")
        }
    }
}

/// Apple Notes has no files that other apps may open, so it is asked with a script. Nothing in it is changed.
nonisolated struct AppleNotesSource: NotesSource {
    static let script = """
    function run(argv) {
        const app = Application('com.apple.Notes');
        return JSON.stringify(argv[0] === 'folders' ? folders(app) : notes(app, argv[1], argv.slice(2)));
    }

    function folders(app) {
        const found = {}, parents = {}, order = [];
        // Some versions list inner folders in the account too, so a place comes only from the folder around it.
        const visit = folder => {
            const id = folder.id();
            if (found[id]) return;
            found[id] = folder;
            order.push(id);
            folder.folders().forEach(inner => { parents[inner.id()] = id; visit(inner); });
        };
        app.accounts().forEach(account => account.folders().forEach(visit));
        const names = {};
        order.forEach(id => { names[id] = found[id].name().replace(/\\//g, '-'); });
        const path = id => parents[id] ? path(parents[id]) + '/' + names[id] : names[id];
        return order.map(id => {
            const ids = found[id].notes.id(), locked = found[id].notes.passwordProtected();
            return { id: id, path: path(id), notes: ids.filter((_, i) => !locked[i]), locked: locked.filter(Boolean).length };
        });
    }

    function notes(app, space, ids) {
        const found = [];
        ids.forEach((id, number) => {
            try {
                const note = app.notes.byId(id), files = [];
                const entry = { id: id, title: note.name(), html: note.body(), created: note.creationDate().getTime(), modified: note.modificationDate().getTime(), files: files, lost: 0 };
                note.attachments().forEach((attachment, index) => {
                    let name = null;
                    try { name = attachment.name(); } catch (error) {}
                    // Tables and links are attachments without a file, and pictures are already in the text.
                    if (!name || !/\\.[A-Za-z0-9]{1,8}$/.test(name) || /\\.(png|jpe?g|heic|gif|tiff?|webp)$/i.test(name)) return;
                    const path = space + '/' + number + '-' + index;
                    try { app.save(attachment, { in: Path(path) }); files.push({ name: name, path: path }); } catch (error) { entry.lost += 1; }
                });
                found.push(entry);
            } catch (error) {
                // -1743: the user did not allow it, which is true for every other note too.
                if (error.errorNumber === -1743) throw error;
            }
        });
        return found;
    }
    """

    func folders() async throws -> [NotesFolder] { try await ask(["folders"]) }
    func notes(_ ids: [String], space: URL) async throws -> [AppleNote] { try await ask(["notes", space.path(percentEncoded: false)] + ids) }

    @concurrent private func ask<T: Decodable>(_ arguments: [String]) async throws -> T {
        let (process, output, problems) = (Process(), Pipe(), Pipe())
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", Self.script] + arguments
        (process.standardOutput, process.standardError) = (output, problems)
        try process.run()
        // What it says about problems is short and fits in the pipe while the answer is read.
        let data = await withTaskCancellationHandler { output.fileHandleForReading.readDataToEndOfFile() } onCancel: { process.terminate() }
        process.waitUntilExit()
        try Task.checkCancellation()
        guard process.terminationStatus == 0 else {
            let text = String(decoding: problems.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw text.contains("-1743") ? ImportProblem.denied : ImportProblem.failed(String(text.trimmingCharacters(in: .whitespacesAndNewlines).suffix(200)))
        }
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw ImportProblem.failed(error.localizedDescription) }
    }
}

/// Copies notes into the vault. Running it again adds only what is new.
@Observable
final class NotesImport {
    struct Report: Equatable {
        var added = 0
        var known = 0
        var locked = 0
        var failed = 0
        var lostFiles = 0
    }
    enum State: Equatable { case idle, looking, choosing, importing(done: Int, all: Int), finished(Report), failed(ImportProblem) }

    private(set) var state = State.idle
    private(set) var folders: [NotesFolder] = []
    var chosen: Set<String> = []
    @ObservationIgnored private let source: any NotesSource
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Few enough to show progress and to keep the pictures of one group in memory.
    private static let group = 8

    init(source: any NotesSource = AppleNotesSource()) { self.source = source }

    var isBusy: Bool { switch state { case .looking, .importing: true; default: false } }

    func look() {
        start { [self] in
            state = .looking
            folders = try await source.folders().filter { !$0.notes.isEmpty || $0.locked > 0 }
            chosen = Set(folders.filter { !$0.isTrash }.map(\.id))
            state = .choosing
        }
    }

    func copy(into model: NotesModel) {
        start { [self] in
            let picked = folders.filter { chosen.contains($0.id) }
            var report = Report(locked: picked.reduce(0) { $0 + $1.locked })
            let before = Set(try await model.run { try $0.imported() })
            var seen = before
            // The innermost folder wins when a note is in the list of the outer one too.
            let depth = { (folder: NotesFolder) in folder.path.count { $0 == "/" } }
            var left: [(id: String, folder: String)] = []
            for folder in picked.sorted(by: { depth($0) > depth($1) }) {
                for id in folder.notes where seen.insert(id).inserted { left.append((id, folder.path)) }
            }
            report.known = Set(picked.flatMap(\.notes)).intersection(before).count
            let all = left.count
            state = .importing(done: 0, all: all)
            var done = 0
            defer { Task { await model.reload() } }
            while !left.isEmpty {
                let part = Array(left.prefix(Self.group))
                left.removeFirst(part.count)
                try await add(part, to: model, &report)
                done += part.count
                state = .importing(done: done, all: all)
            }
            state = .finished(report)
        }
    }

    private func add(_ part: [(id: String, folder: String)], to model: NotesModel, _ report: inout Report) async throws {
        let space = FileManager.default.temporaryDirectory.appending(path: "noter-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: space, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: space) }
        let notes = try await source.notes(part.map(\.id), space: space)
        report.failed += part.count - notes.count
        for note in notes {
            try Task.checkCancellation()
            guard let folder = part.first(where: { $0.id == note.id })?.folder else { continue }
            report.lostFiles += note.lost
            do {
                let path = try await model.run(.writing(["Apple Notes"])) { core in
                    let files = try note.files.map { ForeignFile(name: $0.name, data: try Data(contentsOf: URL(filePath: $0.path))) }
                    return try core.importNote(note: ForeignNote(source: note.id, folder: "Apple Notes/" + folder, title: note.title, html: note.html, createdMs: Int64(note.created), modifiedMs: Int64(note.modified), files: files))
                }
                if path == nil { report.known += 1 } else { report.added += 1 }
            } catch is CancellationError { throw CancellationError() } catch { report.failed += 1 }
        }
    }

    /// What is already copied stays.
    func stop() { task?.cancel() }
    func close() { if !isBusy { state = .idle } }
    func settle() async { await task?.value }

    private func start(_ work: @escaping () async throws -> Void) {
        guard !isBusy else { return }
        task = Task {
            do { try await work() } catch let problem as ImportProblem { state = .failed(problem) } catch is CancellationError { state = .idle } catch {
                state = .failed(.failed(error.localizedDescription))
            }
        }
    }
}

struct ImportCard: View {
    let model: AppModel

    var body: some View {
        let notes = model.appleNotes
        Card(title: tr("Import notes"), note: tr("Notes are copied to the folder Apple Notes with their dates and pictures. Apple does not tell which items of its checklists are done, so they become plain lists.")) {
            SettingRow(title: "Apple Notes", detail: detail(notes)) { actions(notes) }
            if notes.state == .choosing {
                ForEach(notes.folders) { folder in
                    SwitchRow(title: folder.path, detail: [tr("Notes: \(folder.notes.count)"), folder.locked > 0 ? tr("locked: \(folder.locked)") : nil].compactMap(\.self).joined(separator: ", "),
                              isOn: Binding(get: { notes.chosen.contains(folder.id) }, set: { if $0 { notes.chosen.insert(folder.id) } else { notes.chosen.remove(folder.id) } }))
                }
            }
        }
    }

    @ViewBuilder private func actions(_ notes: NotesImport) -> some View {
        HStack(spacing: 10) {
            switch notes.state {
            case .idle, .finished: Button(tr("Choose folders…")) { notes.look() }.buttonStyle(MainButton(quiet: true))
            case .looking:
                ProgressView().controlSize(.small)
                Button(tr("Cancel")) { notes.stop() }.buttonStyle(MainButton(quiet: true))
            case .choosing:
                Button(tr("Cancel")) { notes.close() }.buttonStyle(MainButton(quiet: true))
                Button(tr("Import")) { notes.copy(into: model) }.buttonStyle(MainButton()).disabled(notes.chosen.isEmpty)
            case .importing(let done, let all):
                ProgressView(value: Double(done), total: Double(max(all, 1))).frame(width: 110)
                Button(tr("Stop")) { notes.stop() }.buttonStyle(MainButton(quiet: true))
            case .failed(let problem):
                if problem == .denied {
                    Button(tr("Open Settings")) { if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") { NSWorkspace.shared.open(url) } }.buttonStyle(MainButton())
                }
                Button(tr("Try again")) { notes.look() }.buttonStyle(MainButton(quiet: true))
            }
        }
        .fixedSize()
    }

    private func detail(_ notes: NotesImport) -> String {
        switch notes.state {
        case .idle: tr("Noter asks Apple Notes for a copy and changes nothing there")
        case .looking: tr("Looking at your folders. The system may ask for permission.")
        case .choosing: tr("Choose what to copy")
        case .importing(let done, let all): tr("\(done) of \(all) notes")
        case .failed(let problem): problem.localizedDescription
        case .finished(let report):
            [tr("Added: \(report.added)"), report.known > 0 ? tr("already here: \(report.known)") : nil, report.locked > 0 ? tr("locked: \(report.locked)") : nil,
             report.failed > 0 ? tr("not copied: \(report.failed)") : nil, report.lostFiles > 0 ? tr("files not copied: \(report.lostFiles)") : nil].compactMap(\.self).joined(separator: ", ")
        }
    }
}

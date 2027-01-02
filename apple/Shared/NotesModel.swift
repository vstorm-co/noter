import Foundation
import NoterCore
import Observation
import PDFKit

/// The open folder and what is written in it: lists, the open note and board, saving, and changes from outside.
/// Each app adds its own screens and what only its system has.
@Observable
class NotesModel {
    private(set) var vault: URL?
    private(set) var notes: [NoteSummary] = []
    private(set) var folders: [String] = []
    private(set) var tags: [TagCount] = []
    private(set) var templates: [NoteSummary] = []
    private(set) var folderTemplates: [FolderTemplate] = []
    private(set) var knownProperties: [KnownProperty] = []
    /// The name of a new property is being written above the note.
    var addingProperty = false
    /// Notes without boards and the templates they are made from.
    var allNotes: [NoteSummary] { notes.filter { !$0.path.hasPrefix("templates/") && !$0.board } }
    /// Files that are not notes, without the ones in `attachments`.
    private(set) var files: [VaultFile] = []
    private(set) var trash: [TrashItem] = []
    private(set) var tasks: [DatedTask] = []
    var document: Document?
    /// The board on screen, or the last one. It is saved like the open note.
    var board: Document?
    var openDocuments: [Document] { [document, board].compactMap(\.self) }
    /// Notes that a sync service has not downloaded to this device yet.
    private(set) var waiting: Set<String> = []
    /// Notes with a version from another device that could not be merged without the user.
    private(set) var conflicted: Set<String> = []
    var message: String? { didSet { undo = nil } }
    /// Takes back what the message is about.
    private(set) var undo: (() async -> Void)?

    @ObservationIgnored let reminders = Reminders(center: SystemReminderCenter())
    @ObservationIgnored let events: Events
    @ObservationIgnored let playback = Playback()
    @ObservationIgnored private(set) lazy var encrypted = EncryptedSync(notes: self)
    @ObservationIgnored private(set) var core: Noter?
    @ObservationIgnored private(set) var access: FileAccess?
    /// Files of this folder that stay on this device, such as the index.
    @ObservationIgnored private(set) var data: URL?
    @ObservationIgnored private var preparing: Task<Void, Never>?
    @ObservationIgnored private var pictureTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var waitTask: Task<Void, Never>?
    /// Seconds until the folder is read again. Offline nothing arrives, so it grows while the same notes are missing.
    @ObservationIgnored private var pause = 5
    @ObservationIgnored private var asked: [String] = []
    @ObservationIgnored private var saving = false
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var refreshAgain = false
    @ObservationIgnored private var pictures: [String: PlatformImage] = [:]

    init(events: Events = Events(source: SystemEventSource())) { self.events = events }

    static func title(of path: String) -> String {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        return name.lowercased().hasSuffix(".md") ? String(name.dropLast(3)) : name
    }

    // MARK: Opening a folder

    /// `data` is a folder for the index and the history. It stays on this device, outside the notes, which may be synced.
    func connect(to url: URL, data: String, access: FileAccess) async throws {
        let path = url.path(percentEncoded: false)
        let opened = try await Task.detached { try Noter.open(vaultFolder: path, dataFolder: data) }.value
        self.access?.stop()
        waitTask?.cancel()
        pictureTask?.cancel()
        pictureTask = nil
        (core, vault, document, board, self.access, self.data) = (opened, url, nil, nil, access, URL(filePath: data))
        (waiting, conflicted) = ([], [])
        pictures.removeAll()
        playback.close()
        access.start()
    }

    /// Opens the last folder once, whether the window or a shortcut asks first.
    func prepare() async {
        let task = preparing ?? Task { await openLast() }
        preparing = task
        await task.value
    }

    /// Each app remembers its folder in its own way.
    func openLast() async {}

    /// Brings a note on screen from outside of the app.
    func present(_ path: String) async {}

    /// The core reads files and waits for locks, so it never runs on the main thread.
    func run<T: Sendable>(_ use: FileUse, _ work: @escaping @Sendable (Noter) throws -> T) async throws -> T {
        guard let core, let access else { throw CancellationError() }
        return try await access.perform(use) { try work(core) }
    }

    /// Runs an action and shows its error. Returns nil when it failed.
    @discardableResult
    func attempt<T: Sendable>(_ use: FileUse, _ work: @escaping @Sendable (Noter) throws -> T) async -> T? {
        do { return try await run(use, work) } catch { report(error); return nil }
    }

    func run<T: Sendable>(_ work: @escaping @Sendable (Noter) throws -> T) async throws -> T { try await run(.none, work) }

    @discardableResult
    func attempt<T: Sendable>(_ work: @escaping @Sendable (Noter) throws -> T) async -> T? { await attempt(.none, work) }

    // MARK: Recordings

    /// Plays a file of the vault that a note links to, and goes on from the same place when it was only paused.
    func listen(to path: String, from moment: TimeInterval?) {
        guard let vault else { return }
        let name = path.split(separator: "/").last.map(String.init) ?? path
        attemptPlayback { playback in
            if moment == nil, playback.recording == name { return try playback.toggle() }
            try playback.play(name, at: vault.appending(path: path), from: moment ?? 0)
        }
    }

    func togglePlayback() { attemptPlayback { try $0.toggle() } }

    /// Starting sound can fail, for example when no device can play it.
    func attemptPlayback(_ action: (Playback) throws -> Void) {
        do { try action(playback) } catch { message = tr("The recording cannot be played: \(error.localizedDescription)") }
    }

    // MARK: Lists

    func reload() async {
        let nextWeek = Day.iso(adding: 7)
        guard let all = await attempt({ core in
            (try core.notes(), try core.folders(), try core.tags(), try core.templates(), try core.trash(), try core.datedTasks(until: nextWeek),
             try core.folderTemplates(), try core.knownProperties(), core.waitingNotes(), try core.files())
        }) else { return }
        let missing: [String]
        (notes, folders, tags, templates, trash, tasks, folderTemplates, knownProperties, missing, files) = all
        waiting = Set(missing)
        if pictureTask == nil {
            pictureTask = Task(priority: .background) { [weak self] in
                await self?.readPictures()
                if !Task.isCancelled { self?.pictureTask = nil }
            }
        }
        await updateInfo()
        await updateReminders()
    }

    /// Later tasks count too: Noter may stay closed until they are due.
    func updateReminders() async {
        guard reminders.isOn, let all = await attempt({ try $0.datedTasks(until: "9999-12-31") }) else { return }
        await reminders.update(all)
    }

    /// The line below the name of a note in a list.
    func preview(of note: NoteSummary) -> String {
        if waiting.contains(note.path) { return tr("Not downloaded yet") }
        return note.readable ? note.preview : tr("Cannot be opened as text")
    }

    func search(_ query: String) async -> [NoteSummary] {
        (try? await run { try $0.search(query: query, limit: 30) }) ?? []
    }

    /// Called when files change on disk, whoever changed them.
    func refresh() async {
        guard !refreshing else { refreshAgain = true; return }
        refreshing = true
        defer { refreshing = false }
        repeat {
            refreshAgain = false
            guard let changed = await attempt({ try $0.refresh() }) else { return }
            for document in openDocuments where changed.contains(document.path) { await reloadDocument(document) }
            if !changed.isEmpty { pictures.removeAll() }
            await reload()
            await followSync()
        } while refreshAgain
    }

    /// After something other than an edit changed many notes at once.
    func reloadAll() async {
        for document in openDocuments { await reloadDocument(document) }
        await reload()
    }

    func reloadDocument(_ document: Document) async {
        guard document.conflict == nil else { return }
        // Unsaved writing goes through a save, which merges both sides.
        guard document.text == document.base else { return await saveNow() }
        let path = document.path
        do {
            let text = try await run(.reading(path)) { try $0.read(path: path) }
            if document.text == document.base { document.load(text) }
        } catch NoterError.NotFound {
            if self.document === document { self.document = nil }
            if board === document { closeBoard() }
        } catch NoterError.NotDownloaded {
            // The text on screen stays; the new one follows.
            wait(for: path)
        } catch {
            report(error)
        }
    }

    /// The board on screen is gone.
    func closeBoard() { board = nil }

    // MARK: Changes from other devices

    /// Gets what is missing and merges what was changed on two devices.
    func followSync() async {
        guard let access else { return }
        if !waiting.isEmpty { requestDownloads() }
        let found = await access.withOtherVersions(notes.map(\.path))
        var open: Set<String> = []
        for path in found where await !settle(path) { open.insert(path) }
        let new = open.subtracting(conflicted)
        conflicted = open
        if !new.isEmpty {
            report(tr("Changed on two devices: \(new.sorted().map(Self.title).joined(separator: ", ")). Open it to choose what stays."))
        }
    }

    private func wait(for path: String) {
        waiting.insert(path)
        requestDownloads()
    }

    /// Not every service tells when a file has arrived, so the folder is read again after a while.
    private func requestDownloads() {
        guard let access, waitTask == nil else { return }
        let paths = waiting.sorted()
        pause = paths == asked ? min(pause * 2, 60) : 5
        asked = paths
        let pause = pause
        waitTask = Task { [weak self] in
            async let downloads: Void = access.download(paths)
            try? await Task.sleep(for: .seconds(pause))
            _ = await downloads
            guard !Task.isCancelled else { return }
            self?.waitTask = nil
            await self?.refresh()
        }
    }

    /// Whether all versions of the note are in it now. Otherwise the open note shows the conflict.
    private func settle(_ path: String) async -> Bool {
        guard let core, let access else { return true }
        let shown = openDocuments.first { $0.path == path }
        if let shown {
            await save(shown)
            guard shown.conflict == nil, shown.text == shown.base else { return false }
        }
        do {
            let conflict = try await access.settle(path, in: core)
            if let shown {
                await reloadDocument(shown)
                // Writing during the merge may have its own conflict, which has to be settled first.
                if shown.conflict == nil { shown.conflict = conflict }
            }
            return conflict == nil
        } catch {
            // A version may not be downloaded yet. It stays with the service, and the next refresh tries again.
            return false
        }
    }

    // MARK: The open note

    func show(_ path: String) async {
        guard document?.path != path else { return }
        await saveNow()
        guard document?.conflict == nil else { return report(tr("Resolve the conflict in this note first.")) }
        let text: String
        do { text = try await run(.reading(path)) { try $0.read(path: path) } } catch NoterError.NotDownloaded { return wait(for: path) } catch { return report(error) }
        document = Document(path: path, text: text)
        addingProperty = false
        if conflicted.contains(path), await settle(path) { conflicted.remove(path) }
        await updateInfo()
    }

    func updateInfo() async {
        guard let document else { return }
        let path = document.path
        if let info = try? await run({ try $0.info(path: path) }), document.path == path { document.info = info }
    }

    func edited(_ body: String) {
        guard let document else { return }
        document.body = body
        scheduleSave()
    }

    func edited(frontmatter: String) {
        let lines = frontmatter.trimmingCharacters(in: .whitespacesAndNewlines)
        edited(properties: lines.isEmpty ? "" : "---\n\(lines)\n---\n")
    }

    /// `block` is the whole frontmatter with its `---` lines.
    func edited(properties block: String) {
        document?.frontmatter = block
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { await self?.saveNow() }
        }
    }

    func saveNow() async {
        saveTask?.cancel()
        for document in openDocuments { await save(document) }
    }

    func save(_ document: Document) async {
        while saving { try? await Task.sleep(for: .milliseconds(10)) }
        guard document.conflict == nil, document.text != document.base else { return }
        saving = true
        let (path, base, text) = (document.path, document.base, document.text)
        let outcome = await attempt(.writing([path])) { try $0.save(path: path, base: base, text: text) }
        saving = false
        apply(outcome, saved: text, to: document)
        encrypted.changed()
        await reload()
    }

    func apply(_ outcome: SaveOutcome?, saved text: String, to document: Document) {
        switch outcome {
        case .saved: document.base = text
        case .merged(let merged):
            if document.text == text {
                document.load(merged)
            } else {
                // Typed during the save: the next save merges from the text it was based on.
                document.base = text
                scheduleSave()
            }
        case .conflict(let onDisk, let chunks): document.conflict = SaveConflict(onDisk: onDisk, chunks: chunks)
        case nil: break
        }
    }

    func resolveConflict(in document: Document, with text: String) async {
        guard let conflict = document.conflict else { return }
        document.load(text)
        document.base = conflict.onDisk
        document.conflict = nil
        await saveNow()
        let path = document.path
        guard conflicted.contains(path), document.conflict == nil, document.text == document.base else { return }
        do {
            if let other = conflict.other { try await access?.resolve(path, other.text) }
            // A third device may have its version too.
            if await settle(path) { conflicted.remove(path) }
        } catch { report(error) }
    }

    static var addsStandardProperties: Bool { UserDefaults.standard.object(forKey: Preference.standardProperties) as? Bool ?? true }

    func createFolder(_ name: String) async {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        await attempt(.writing([name])) { try $0.createFolder(path: name) }
        await reload()
    }

    func rename(to title: String) async {
        guard let document, title != document.title else { return }
        await move(document.path, to: document.folder, title: title)
    }

    func move(_ path: String, to folder: String, title: String? = nil) async {
        await saveNow()
        guard await relocate(path, to: folder, title: title) != nil else { return }
        await reload()
    }

    /// Moves a file and the links to it, without reading the lists again.
    func relocate(_ path: String, to folder: String, title: String? = nil) async -> RenameReport? {
        let file = (path as NSString).lastPathComponent as NSString
        let name = title ?? file.deletingPathExtension
        let linked = (try? await run { try $0.fileLinks(path: path).map(\.path) }) ?? []
        let full = file.pathExtension.isEmpty ? name : "\(name).\(file.pathExtension)"
        let target = folder.isEmpty ? full : "\(folder)/\(full)"
        guard let report = await attempt(.moving(path, to: target, updating: linked), { try $0.renameNote(path: path, folder: folder, title: name) }) else { return nil }
        // The document and the screen that shows it get the new path together, or the screen would open the note again.
        for document in openDocuments where document.path == path { document.path = report.path }
        moved(path, to: report.path)
        for document in openDocuments where document.path == report.path || report.updatedNotes.contains(document.path) { await reloadDocument(document) }
        if !report.failedNotes.isEmpty {
            self.report(tr("Links could not be updated in: \(report.failedNotes.map(Self.title).joined(separator: ", "))."))
        }
        return report
    }

    func pin(_ note: NoteSummary) async {
        let (path, pinned) = (note.path, !note.pinned)
        _ = await changeFile(in: path) { try $0.setPinned(path: path, pinned: pinned) }
    }

    /// A file has a new path.
    func moved(_ path: String, to new: String) {}

    // MARK: Tasks

    /// A task that repeats goes on from `today`.
    func complete(_ item: DatedTask, today: String = Day.iso()) async -> TaskChange? {
        let (path, task) = (item.path, item.task)
        return await changeFile(in: path) { try $0.completeTask(path: path, line: task.line, source: task.source, today: today) }
    }

    func move(_ item: DatedTask, to due: String) async -> TaskChange? {
        let (path, task) = (item.path, item.task)
        return await changeFile(in: path) { try $0.moveTask(path: path, line: task.line, source: task.source, due: due) }
    }

    /// Without `time` the task is for the whole day.
    func schedule(_ item: DatedTask, to due: String, at time: String?) async -> TaskChange? {
        let (path, task) = (item.path, item.task)
        return await changeFile(in: path) { try $0.scheduleTask(path: path, line: task.line, source: task.source, due: due, time: time) }
    }

    func undo(_ change: TaskChange) async -> Bool { await changeFile(in: change.path) { try $0.undoTaskChange(change: change) } != nil }

    func add(_ task: QuickTask) async -> Bool { await changeFile(in: tasksNote()) { try $0.addTask(task: task) } != nil }

    /// Saves unsaved writing first and then reads the open note and board again, so that both changes stay.
    private func changeFile<T: Sendable>(in path: String, _ work: @escaping @Sendable (Noter) throws -> T) async -> T? {
        await saveNow()
        let result = await attempt(.writing([path]), work)
        for document in openDocuments { await reloadDocument(document) }
        // A refused change means that the list is older than the file.
        if result == nil { await refresh() } else { await reload() }
        return result
    }

    /// Adds text that was not typed, such as a transcript. The note may be open or changed by another program at the same time,
    /// so it goes through the same comparison as every save.
    func change(_ path: String, _ edit: @escaping @Sendable (String) -> String) async -> Bool {
        await saveNow()
        let outcome = await attempt(.writing([path])) { core in
            let base = try core.read(path: path)
            return try core.save(path: path, base: base, text: edit(base))
        }
        for document in openDocuments where document.path == path { await reloadDocument(document) }
        await reload()
        switch outcome {
        case .saved, .merged: return true
        case .conflict, nil: return false
        }
    }

    // MARK: Pictures

    /// Returns a loaded picture, or loads it and calls `ready`.
    func picture(_ target: LinkTarget, ready: @escaping @MainActor () -> Void) -> PlatformImage? {
        guard let document else { return nil }
        let (key, from) = ("\(document.path)|\(target.name)", document.path)
        if let known = pictures[key] { return known.size == .zero ? nil : known }
        guard Self.isPicture(target) else { return nil }
        pictures[key] = PlatformImage()
        Task {
            guard let image = await loadPicture(target, from: from) else { return }
            pictures[key] = image
            ready()
        }
        return nil
    }

    private static func isPicture(_ target: LinkTarget) -> Bool {
        ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "pdf"].contains((target.name as NSString).pathExtension.lowercased())
    }

    /// A picture or the first page of a PDF that the note `from` shows.
    func loadPicture(_ target: LinkTarget, from: String) async -> PlatformImage? {
        guard let vault, Self.isPicture(target), let found = try? await run({ try $0.resolveLink(from: from, target: target.name, wiki: target.wiki) }) else { return nil }
        let file = vault.appending(path: found)
        guard let data = try? await run(.reading(found), { _ in try Data(contentsOf: file) }) else { return nil }
        return file.pathExtension.lowercased() == "pdf"
            ? PDFDocument(data: data)?.page(at: 0)?.thumbnail(of: CGSize(width: 480, height: 640), for: .cropBox)
            : PlatformImage(data: data)
    }

    // MARK: History and trash

    func versions() async -> [Version] {
        guard let path = document?.path else { return [] }
        return await attempt { try $0.versions(path: path) } ?? []
    }

    func diff(version: Int64) async -> [DiffLine] {
        guard let path = document?.path else { return [] }
        return await attempt { try $0.versionDiff(path: path, id: version) } ?? []
    }

    func restore(version: Int64) async {
        await saveNow()
        guard let document else { return }
        let path = document.path
        guard await attempt(.writing([path]), { try $0.restoreVersion(path: path, id: version) }) != nil else { return }
        await reloadDocument(document)
        await reload()
    }

    func delete(_ path: String) async {
        await delete([path])
    }

    func trashText(_ item: TrashItem) async -> String { await attempt { try $0.trashText(id: item.id) } ?? "" }

    /// Puts a deleted file back. Returns its path.
    func putBack(_ item: TrashItem) async -> String? {
        let path = await attempt(.writing([item.originalPath])) { try $0.restoreFromTrash(id: item.id) }
        await reload()
        return path
    }

    func deleteForever(_ item: TrashItem) async {
        await attempt { try $0.deleteForever(id: item.id) }
        await reload()
    }

    // MARK: Messages

    func report(_ error: Error) {
        switch error {
        case is CancellationError: break
        case NoterError.InvalidPath: report(tr("This name cannot be used."))
        case NoterError.InvalidEdit: report(tr("This change does not fit the file. Nothing was edited."))
        case NoterError.NotFound(let path): report(tr("Not found: \(path)"))
        case NoterError.AlreadyExists(let path): report(tr("This name already exists: \(Self.title(of: path))"))
        case NoterError.NotDownloaded(let path): report(tr("“\(Self.title(of: path))” is not on this device yet. Try again when it is downloaded."))
        case NoterError.NotText: report(tr("This file cannot be opened as text. It was not changed."))
        case NoterError.Io(let detail): report(tr("File error: \(detail)"))
        case NoterError.Storage(let detail): report(Self.storageError(detail))
        case NoterError.TaskChanged(let path): report(tr("The task has changed in “\(Self.title(of: path))”. Nothing was edited. Check it and try again."))
        case NoterError.UnknownRepeat(let rule): report(tr("Noter does not understand the repeat rule “\(rule)”, so the task was left as it is."))
        case NoterError.Git(let detail): report("Git: \(detail)")
        default: report(error.localizedDescription)
        }
    }

    private func report(_ text: String) { message = text }

    func takeBack() {
        guard let undo else { return }
        Task { await undo() }
    }

    func offer(_ text: String, undo action: @escaping () async -> Void) {
        message = text
        undo = { [weak self] in
            self?.message = nil
            await action()
        }
    }

    private static func storageError(_ detail: String) -> String {
        #if os(macOS)
        tr("Database error on this Mac: \(detail)")
        #else
        tr("Database error on this iPhone: \(detail)")
        #endif
    }
}

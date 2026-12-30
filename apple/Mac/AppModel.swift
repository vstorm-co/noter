import AppKit
import CryptoKit
import NoterCore
import Observation
import PDFKit
import UniformTypeIdentifiers

/// The open note. The body is edited apart from the properties; together they are the file.
@Observable
final class Document {
    var path: String
    var frontmatter: String
    var body: String
    /// The file as last read or written: what a save is compared with.
    @ObservationIgnored var base: String
    var info: NoteInfo?
    /// Recordings without a transcript when the note was last read or written.
    var recordings: [String] = []
    var conflict: SaveConflict?

    init(path: String, text: String) {
        let parts = splitNote(text: text)
        (self.path, base, frontmatter, body) = (path, text, parts.frontmatter, parts.body)
    }

    var text: String { frontmatter + body }
    var folder: String { path.contains("/") ? String(path[..<path.lastIndex(of: "/")!]) : "" }
    var title: String { AppModel.title(of: path) }

    func load(_ text: String) {
        write(text)
        base = text
    }

    /// New writing: it differs from the file until it is saved.
    func write(_ text: String) {
        let parts = splitNote(text: text)
        (frontmatter, body) = (parts.frontmatter, parts.body)
    }
}

struct SaveConflict: Equatable {
    let onDisk: String
    let chunks: [MergeChunk]
}

@Observable
final class AppModel {
    enum Place: Hashable { case all, today, calendar, graph, folder(String), tag(String), board(String), trash, settings }
    enum Panel: Equatable { case history, terminal, changes, sync }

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
    private(set) var trash: [TrashItem] = []
    private(set) var tasks: [DatedTask] = []
    private(set) var document: Document?
    /// The board on screen, or the last one. It is saved like the open note.
    private(set) var board: Document?
    private var openDocuments: [Document] { [document, board].compactMap(\.self) }
    private(set) var git: GitStatus?
    private(set) var syncing = false
    private(set) var tools: [Tool]?
    private(set) var terminals: [TerminalSession] = []
    private(set) var changes: [NoteChange] = []
    var terminal: TerminalSession.ID?
    var place = Place.all {
        didSet {
            if case .board(let path) = place { Task { await openBoard(path) } } else { noteBeside = false }
            if place == .graph { graphAround = nil }
        }
    }
    /// The open note is shown next to the board.
    var noteBeside = false
    /// The graph shows only what is linked to this note.
    var graphAround: String?
    var panel: Panel?
    var paletteOpen = false
    var message: String?

    @ObservationIgnored let editor = EditorProxy()
    @ObservationIgnored let reminders = Reminders(center: SystemReminderCenter())
    @ObservationIgnored let events: Events
    @ObservationIgnored let recorder: Recorder
    @ObservationIgnored let speech: SpeechSettings
    @ObservationIgnored let transcription: Transcription
    /// A recording that waits until the user has read the reminder.
    var recordingWish: RecordingWish?
    @ObservationIgnored var finishingRecording: Task<Void, Never>?
    var isFinishingRecording: Bool { finishingRecording != nil }
    @ObservationIgnored private var core: Noter?
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var saving = false
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var refreshAgain = false
    @ObservationIgnored private var pictures: [String: NSImage] = [:]
    @ObservationIgnored private(set) var session: Int64?

    init(events: Events = Events(source: SystemEventSource()), recorder: Recorder = Recorder(capture: SystemAudioCapture()),
         speech: SpeechSettings = SpeechSettings(), services: Transcription.Services? = nil) {
        (self.events, self.recorder, self.speech) = (events, recorder, speech)
        transcription = Transcription(services: services ?? Transcription.Services(transcriber: speech.transcriber, summariser: speech.summariser))
        transcription.change = { [weak self] note, edit in await self?.change(note, edit) ?? false }
    }

    static func title(of path: String) -> String {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        return name.lowercased().hasSuffix(".md") ? String(name.dropLast(3)) : name
    }

    // MARK: Opening a folder

    func openLastVault() async {
        if let path = UserDefaults.standard.string(forKey: Preference.vault) { await open(URL(filePath: path)) }
    }

    func chooseVault() async {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles, panel.canCreateDirectories) = (true, false, true)
        panel.prompt = tr("Open")
        panel.message = tr("Choose a folder with notes or create a new one.")
        if panel.runModal() == .OK, let url = panel.url { await open(url) }
    }

    func open(_ url: URL) async {
        await saveNow()
        guard openDocuments.allSatisfy({ $0.conflict == nil }) else { return report(tr("Resolve the conflict in the open note first.")) }
        // Both belong to notes of the folder that is about to close.
        await finishRecording(transcribing: false)
        await transcription.cancelAll()
        await saveNow()
        do {
            let (path, data) = (url.path(percentEncoded: false), try Self.dataFolder(for: url))
            let opened = try await Task.detached { try Noter.open(vaultFolder: path, dataFolder: data) }.value
            terminals.forEach { $0.stop() }
            (core, vault, document, board, terminals, terminal, session) = (opened, url, nil, nil, [], nil, nil)
            (place, panel, changes) = (.all, nil, [])
            pictures.removeAll()
            UserDefaults.standard.set(path, forKey: Preference.vault)
            watcher = FolderWatcher(folder: path) { [weak self] in Task { await self?.refresh() } }
            await reload()
            if let first = allNotes.first(where: \.readable) { await show(first.path) }
            await updateGit()
            await recoverRecordings()
        } catch {
            report(error)
        }
    }

    /// The index and history stay on this Mac, outside the folder that may be synced.
    static func dataFolder(for vault: URL) throws -> String {
        let path = vault.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        let name = SHA256.hash(data: Data(path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return support.appending(path: "Noter/\(name)").path(percentEncoded: false)
    }

    /// The core reads files and waits for locks, so it never runs on the main thread.
    func run<T: Sendable>(_ work: @escaping @Sendable (Noter) throws -> T) async throws -> T {
        guard let core else { throw CancellationError() }
        return try await Task.detached(priority: .userInitiated) { try work(core) }.value
    }

    /// Runs an action and shows its error. Returns nil when it failed.
    @discardableResult
    func attempt<T: Sendable>(_ work: @escaping @Sendable (Noter) throws -> T) async -> T? {
        do { return try await run(work) } catch { report(error); return nil }
    }

    private var beforeSettings = Place.all
    var settingsPart = SettingsView.Part.general

    func openSettings(_ part: SettingsView.Part = .general) {
        settingsPart = part
        guard place != .settings else { return }
        (beforeSettings, place) = (place, .settings)
    }

    func closeSettings() { place = beforeSettings }

    // MARK: Lists

    func reload() async {
        let nextWeek = Day.iso(adding: 7)
        guard let all = await attempt({ core in
            (try core.notes(), try core.folders(), try core.tags(), try core.templates(), try core.trash(), try core.datedTasks(until: nextWeek),
             try core.folderTemplates(), try core.knownProperties())
        }) else { return }
        (notes, folders, tags, templates, trash, tasks, folderTemplates, knownProperties) = all
        await updateInfo()
        await updateReminders()
    }

    /// Later tasks count too: Noter may stay closed until they are due.
    func updateReminders() async {
        guard reminders.isOn, let all = await attempt({ try $0.datedTasks(until: "9999-12-31") }) else { return }
        await reminders.update(all)
    }

    var visibleNotes: [NoteSummary] {
        switch place {
        case .all, .today, .calendar, .graph, .board, .trash, .settings: allNotes
        case .folder(let folder): notes.filter { !$0.board && $0.path.hasPrefix(folder + "/") }
        case .tag(let tag): notes.filter { !$0.board && $0.tags.contains { Self.matches($0, tag) } }
        }
    }

    private static func matches(_ tag: String, _ wanted: String) -> Bool {
        let (tag, wanted) = (tag.lowercased(), wanted.lowercased())
        return tag == wanted || tag.hasPrefix(wanted + "/")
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
            if session != nil { await updateChanges() }
        } while refreshAgain
    }

    private func reloadDocument(_ document: Document) async {
        guard document.conflict == nil else { return }
        // Unsaved writing goes through a save, which merges both sides.
        guard document.text == document.base else { return await saveNow() }
        let path = document.path
        do {
            let text = try await run { try $0.read(path: path) }
            if document.text == document.base { document.load(text) }
        } catch NoterError.NotFound {
            if self.document === document { self.document = nil }
            if board === document { closeBoard() }
        } catch {
            report(error)
        }
    }

    // MARK: The open note

    func show(_ path: String) async {
        if notes.contains(where: { $0.path == path && $0.board }) { return place = .board(path) }
        if place.showsNotesBeside { (noteBeside, panel) = (true, nil) }
        guard document?.path != path else { return }
        await saveNow()
        guard document?.conflict == nil else { return report(tr("Resolve the conflict in this note first.")) }
        guard let text = await attempt({ try $0.read(path: path) }) else { return }
        document = Document(path: path, text: text)
        addingProperty = false
        await updateInfo()
    }

    private func openBoard(_ path: String) async {
        guard board?.path != path else { return }
        await saveNow()
        if let board, board.conflict != nil {
            place = .board(board.path)
            return report(tr("Resolve the conflict in this board first."))
        }
        let text = await attempt { try $0.read(path: path) }
        guard place == .board(path) else { return }
        if let text { board = Document(path: path, text: text) } else { place = .all }
    }

    private func closeBoard() {
        board = nil
        if case .board = place { place = .all }
    }

    private func updateInfo() async {
        guard let document else { return }
        let path = document.path
        let text = document.base
        if let (info, recordings) = try? await run({ (try $0.info(path: path), RecordingText.withoutTranscript(in: text)) }), document.path == path {
            document.info = info
            // The menu shows them, and it must not be drawn again after every save.
            if document.recordings != recordings { document.recordings = recordings }
        }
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
        let outcome = await attempt { try $0.save(path: path, base: base, text: text) }
        saving = false
        apply(outcome, saved: text, to: document)
        await reload()
    }

    private func apply(_ outcome: SaveOutcome?, saved text: String, to document: Document) {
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

    /// Saves during quitting, when nothing can wait for a background task.
    func saveBeforeQuitting() -> Bool {
        guard let core else { return true }
        do {
            for document in openDocuments where document.conflict == nil && document.text != document.base {
                apply(try core.save(path: document.path, base: document.base, text: document.text), saved: document.text, to: document)
                if document.conflict != nil { return false }
            }
            return true
        } catch {
            report(error)
            return false
        }
    }

    func resolveConflict(in document: Document, with text: String) async {
        guard let conflict = document.conflict else { return }
        document.load(text)
        document.base = conflict.onDisk
        document.conflict = nil
        await saveNow()
    }

    /// A new note in the chosen folder, from the template of the folder when none is named.
    func create(title: String = tr("Untitled"), template: String? = nil) async {
        let folder = if case .folder(let folder) = place { folder } else { "" }
        let (start, standard) = (template.map { NewNote.fromTemplate(path: $0) } ?? .ofFolder, Self.addsStandardProperties)
        guard let path = await attempt({ try $0.createNote(folder: folder, title: title, start: start, standard: standard) }) else { return }
        if !place.hasList, !place.showsNotesBeside { place = .all }
        await reload()
        await show(path)
        editor.focus()
    }

    /// The graph around the open note, with the note next to it.
    func showConnections() {
        guard let path = document?.path else { return }
        place = .graph
        (graphAround, noteBeside, panel) = (path, true, nil)
    }

    static var addsStandardProperties: Bool { UserDefaults.standard.object(forKey: Preference.standardProperties) as? Bool ?? true }

    func setTemplate(_ template: String?, of folder: String) async {
        await saveNow()
        await attempt { try $0.setFolderTemplate(folder: folder, template: template) }
        for document in openDocuments { await reloadDocument(document) }
        await reload()
    }

    /// Makes a template for a folder and opens it.
    func createTemplate(for folder: String) async {
        let title = folder.isEmpty ? tr("New note") : Self.title(of: folder)
        guard let path = await attempt({ try $0.createNote(folder: "templates", title: title, start: .empty, standard: false) }) else { return }
        await setTemplate(path, of: folder)
        place = .folder("templates")
        await show(path)
        editor.focus()
    }

    func createFolder(_ name: String) async {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        await attempt { try $0.createFolder(path: name) }
        await reload()
    }

    func rename(to title: String) async {
        guard let document, title != document.title else { return }
        await move(document.path, to: document.folder, title: title)
    }

    func move(_ path: String, to folder: String, title: String? = nil) async {
        await saveNow()
        let name = title ?? Self.title(of: path)
        guard let report = await attempt({ try $0.renameNote(path: path, folder: folder, title: name) }) else { return }
        for document in openDocuments where document.path == path || report.updatedNotes.contains(document.path) {
            if document.path == path { document.path = report.path }
            await reloadDocument(document)
        }
        if place == .board(path) { place = .board(report.path) }
        recorder.noteMoved(from: path, to: report.path)
        transcription.noteMoved(from: path, to: report.path)
        await reload()
        if !report.failedNotes.isEmpty {
            self.report(tr("Links could not be updated in: \(report.failedNotes.map(Self.title).joined(separator: ", "))."))
        }
    }

    /// `source` is the file with the link when it is not the open note.
    func open(_ target: LinkTarget, from source: String? = nil) async {
        guard let from = source ?? document?.path, let vault else { return }
        if !target.wiki, let url = URL(string: target.name), let scheme = url.scheme {
            // A note may come from anyone, so it can only open web pages and mail.
            if ["http", "https", "mailto"].contains(scheme.lowercased()) { NSWorkspace.shared.open(url) }
            return
        }
        guard let found = await attempt({ try $0.resolveLink(from: from, target: target.name, wiki: target.wiki) }) else { return }
        if let found, found.lowercased().hasSuffix(".md") {
            await show(found)
        } else if let found {
            let file = vault.appending(path: found)
            let isDocument = UTType(filenameExtension: file.pathExtension).map { $0.conforms(to: .image) || $0.conforms(to: .pdf) || $0.conforms(to: .audio) } == true
            isDocument ? _ = NSWorkspace.shared.open(file) : NSWorkspace.shared.activateFileViewerSelecting([file])
        } else if target.wiki {
            await create(title: target.name)
        } else {
            report(tr("There is no such file: \(target.name)"))
        }
    }

    // MARK: Tasks

    func complete(_ item: DatedTask) async -> TaskChange? {
        let (path, task, today) = (item.path, item.task, Day.iso())
        return await changeTask { try $0.completeTask(path: path, line: task.line, source: task.source, today: today) }
    }

    func move(_ item: DatedTask, to due: String) async -> TaskChange? {
        let (path, task) = (item.path, item.task)
        return await changeTask { try $0.moveTask(path: path, line: task.line, source: task.source, due: due) }
    }

    func undo(_ change: TaskChange) async -> Bool { await changeTask { try $0.undoTaskChange(change: change) } != nil }

    func add(_ task: QuickTask) async -> Bool { await changeTask { try $0.addTask(task: task) } != nil }

    /// Saves unsaved writing first and then reads the open note and board again, so that both changes stay.
    private func changeTask<T: Sendable>(_ work: @escaping @Sendable (Noter) throws -> T) async -> T? {
        await saveNow()
        let result = await attempt(work)
        for document in openDocuments { await reloadDocument(document) }
        // A refused change means that the list is older than the file.
        if result == nil { await refresh() } else { await reload() }
        return result
    }

    /// Adds text that was not typed, such as a transcript. The note may be open or changed by another program at the same time,
    /// so it goes through the same comparison as every save.
    func change(_ path: String, _ edit: @escaping @Sendable (String) -> String) async -> Bool {
        await saveNow()
        let outcome = await attempt { core in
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

    func attach(_ name: String, _ data: Data) async {
        guard let path = await attempt({ try $0.addAttachment(fileName: name, data: data) }) else { return }
        editor.insert("![[\(path.split(separator: "/").last ?? "")]]\n")
    }

    /// Returns a loaded picture, or loads it and calls `ready`.
    func picture(_ target: LinkTarget, ready: @escaping @MainActor () -> Void) -> NSImage? {
        guard let document, let vault else { return nil }
        let (key, from) = ("\(document.path)|\(target.name)", document.path)
        if let known = pictures[key] { return known.size == .zero ? nil : known }
        guard ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "pdf"].contains((target.name as NSString).pathExtension.lowercased()) else { return nil }
        pictures[key] = NSImage()
        Task {
            guard let found = try? await run({ try $0.resolveLink(from: from, target: target.name, wiki: target.wiki) }) else { return }
            let file = vault.appending(path: found)
            let image = file.pathExtension.lowercased() == "pdf"
                ? PDFDocument(url: file)?.page(at: 0)?.thumbnail(of: NSSize(width: 480, height: 640), for: .cropBox)
                : NSImage(contentsOf: file)
            guard let image else { return }
            pictures[key] = image
            ready()
        }
        return nil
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
        guard await attempt({ try $0.restoreVersion(path: path, id: version) }) != nil else { return }
        await reloadDocument(document)
        await reload()
    }

    func delete(_ path: String) async {
        await saveNow()
        guard await attempt({ try $0.delete(path: path) }) != nil else { return }
        if document?.path == path { document = nil }
        if board?.path == path { closeBoard() }
        await reload()
    }

    func trashText(_ item: TrashItem) async -> String { await attempt { try $0.trashText(id: item.id) } ?? "" }

    func restore(_ item: TrashItem) async {
        guard let path = await attempt({ try $0.restoreFromTrash(id: item.id) }) else { return }
        await reload()
        if path.hasSuffix(".md") {
            place = .all
            await show(path)
        }
    }

    func deleteForever(_ item: TrashItem) async {
        await attempt { try $0.deleteForever(id: item.id) }
        await reload()
    }

    // MARK: Git

    func updateGit() async { git = await attempt { try $0.gitStatus() } }

    func connectGit(_ address: String) async {
        let url = address.trimmingCharacters(in: .whitespaces)
        guard await attempt({ try $0.gitConnect(url: url.isEmpty ? nil : url) }) != nil else { return }
        await sync()
    }

    func sync() async {
        guard !syncing else { return }
        syncing = true
        defer { syncing = false }
        await saveNow()
        let outcome = await attempt { try $0.gitSync() }
        await afterGit()
        if case .conflicts = outcome { panel = .sync }
    }

    func gitConflicts() async -> [GitConflict] { await attempt { try $0.gitConflicts() } ?? [] }

    func resolveGit(_ path: String, with text: String) async {
        await attempt { try $0.gitResolveWithText(path: path, text: text) }
        await afterGit()
    }

    func resolveGit(_ path: String, with side: Side) async {
        await attempt { try $0.gitResolveWithSide(path: path, side: side) }
        await afterGit()
    }

    func abortGit() async {
        await attempt { try $0.gitAbortMerge() }
        await afterGit()
    }

    private func afterGit() async {
        for document in openDocuments { await reloadDocument(document) }
        await reload()
        await updateGit()
    }

    // MARK: Terminal

    func openTerminalPanel() async {
        panel = .terminal
        await findTools()
    }

    func findTools() async { if tools == nil { tools = await Tool.installed() } }

    func start(_ tool: Tool) async {
        guard let vault else { return }
        await saveNow()
        guard document?.conflict == nil else { return report(tr("Resolve the conflict in this note first.")) }
        if session == nil { session = await attempt { try $0.beginAgentSession() } }
        // Without the starting point the changes could not be undone.
        guard session != nil else { return }
        let folder = vault.appending(path: document?.folder ?? "")
        let started = TerminalSession(tool: tool, folder: folder)
        terminals.append(started)
        terminal = started.id
        panel = .terminal
    }

    func close(_ closing: TerminalSession) {
        closing.stop()
        terminals.removeAll { $0.id == closing.id }
        if terminal == closing.id { terminal = terminals.last?.id }
    }

    func updateChanges() async {
        guard let session else { return }
        changes = await attempt { try $0.sessionChanges(session: session) } ?? changes
    }

    func diff(change path: String) async -> [DiffLine] {
        guard let session else { return [] }
        return await attempt { try $0.sessionDiff(session: session, path: path) } ?? []
    }

    func undo(change path: String) async {
        guard let session else { return }
        await saveNow()
        guard await attempt({ try $0.undoSessionChange(session: session, path: path) }) != nil else { return }
        for document in openDocuments where document.path == path { await reloadDocument(document) }
        await reload()
        await updateChanges()
    }

    /// Accepts everything so far: the next comparison starts from now.
    func acceptChanges() async {
        await saveNow()
        session = terminals.isEmpty ? nil : await attempt { try $0.beginAgentSession() }
        changes = []
        if panel == .changes { panel = terminals.isEmpty ? nil : .terminal }
    }

    // MARK: Messages

    func report(_ error: Error) {
        switch error {
        case is CancellationError: break
        case NoterError.InvalidPath: report(tr("This name cannot be used."))
        case NoterError.InvalidEdit: report(tr("This change does not fit the file. Nothing was edited."))
        case NoterError.NotFound(let path): report(tr("Not found: \(path)"))
        case NoterError.AlreadyExists(let path): report(tr("This name already exists: \(Self.title(of: path))"))
        case NoterError.NotText: report(tr("This file cannot be opened as text. It was not changed."))
        case NoterError.Io(let detail): report(tr("File error: \(detail)"))
        case NoterError.Storage(let detail): report(tr("Database error on this Mac: \(detail)"))
        case NoterError.TaskChanged(let path): report(tr("The task has changed in “\(Self.title(of: path))”. Nothing was edited. Check it and try again."))
        case NoterError.UnknownRepeat(let rule): report(tr("Noter does not understand the repeat rule “\(rule)”, so the task was left as it is."))
        case NoterError.Git(let detail): report("Git: \(detail)")
        default: report(error.localizedDescription)
        }
    }

    private func report(_ text: String) { message = text }
}

/// Tells about any change below a folder, except inside `.git` and `.noter`.
/// The system calls back on its own queue, so nothing here belongs to the main actor.
nonisolated final class FolderWatcher {
    private final class Box: Sendable {
        let action: @MainActor @Sendable () -> Void
        init(_ action: @escaping @MainActor @Sendable () -> Void) { self.action = action }
    }
    private var stream: FSEventStreamRef?

    init(folder: String, onChange: @escaping @MainActor @Sendable () -> Void) {
        var context = FSEventStreamContext()
        context.info = Unmanaged.passRetained(Box(onChange)).toOpaque()
        context.release = { info in info.map { Unmanaged<AnyObject>.fromOpaque($0).release() } }
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info, let paths = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
            guard FolderWatcher.concernsNotes(paths) else { return }
            let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
            Task { @MainActor in box.action() }
        }
        let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
        stream = FSEventStreamCreate(nil, callback, &context, [folder] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, UInt32(flags))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .global(qos: .utility))
            FSEventStreamStart(stream)
        }
    }

    private static func concernsNotes(_ paths: [String]) -> Bool {
        paths.contains { !$0.contains("/.git/") && !$0.contains("/.noter/") }
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}

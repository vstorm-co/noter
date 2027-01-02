import AppKit
import CryptoKit
import NoterCore
import Observation
import UniformTypeIdentifiers

@Observable
final class AppModel: NotesModel, MeetingModel {
    enum Place: Hashable { case all, today, calendar, graph, folder(String), tag(String), board(String), trash, settings }
    enum Panel: Equatable { case outline, history, terminal, changes, sync, devices }

    private(set) var git: GitStatus?
    private(set) var syncing = false
    private(set) var tools: [Tool]?
    private(set) var terminals: [TerminalSession] = []
    private(set) var changes: [NoteChange] = []
    var terminal: TerminalSession.ID?
    var place = Place.all {
        didSet {
            if case .board(let path) = place { Task { await openBoard(path) } } else { noteBeside = false }
            (growsFrom, selection) = (nil, [])
            if place == .graph { graphAround = nil }
        }
    }
    /// Notes chosen in the list, when there is more than the open one.
    private(set) var selection: Set<String> = []
    /// Where a range of notes starts.
    @ObservationIgnored private var anchor: String?
    /// The open note is shown next to the board.
    var noteBeside = false
    /// Where on the window the note beside grew from, and where it goes back to.
    var growsFrom: CGRect?
    /// The graph shows only what is linked to this note.
    var graphAround: String?
    var panel: Panel?
    /// Versions belong to a note or a board. The panel waits while the screen shows something else, such as a file or Today.
    var shownPanel: Panel? { panel == .history && !showsVersions || panel == .outline && !showsNote ? nil : panel }
    var showsNote: Bool {
        switch place {
        case .today, .calendar, .trash, .settings, .graph, .board: false
        case .all, .folder, .tag: document != nil && openFile == nil
        }
    }
    var showsVersions: Bool {
        switch place {
        case .today, .calendar, .trash, .settings: false
        case .graph: noteBeside && document != nil
        case .board: true
        case .all, .folder, .tag: document != nil
        }
    }
    /// The path of a file shown in place of a note.
    var file: String?
    var paletteOpen = false

    @ObservationIgnored let editor = EditorProxy()
    @ObservationIgnored let recorder: Recorder
    @ObservationIgnored let speech: SpeechSettings
    @ObservationIgnored let language: LanguageSettings
    @ObservationIgnored let transcription: Transcription
    @ObservationIgnored let appleNotes = NotesImport()
    var recordingWish: RecordingWish?
    @ObservationIgnored var finishingRecording: Task<Void, Never>?
    var isFinishingRecording: Bool { finishingRecording != nil }
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private(set) var session: Int64?

    init(events: Events = Events(source: SystemEventSource()), recorder: Recorder = Recorder(capture: SystemAudioCapture()),
         speech: SpeechSettings = SpeechSettings(), language: LanguageSettings = LanguageSettings(), services: Transcription.Services? = nil) {
        (self.recorder, self.speech, self.language) = (recorder, speech, language)
        transcription = Transcription(services: services ?? Transcription.Services(transcriber: speech.transcriber, summariser: {
            guard speech.summarises else { return nil }
            let writer = try language.writer(speech.accounts)
            return { try await writer($0, day: $1) }
        }))
        super.init(events: events)
        transcription.change = { [weak self] note, edit in await self?.change(note, edit) ?? false }
    }

    // MARK: Opening a folder

    override func openLast() async {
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
        guard openDocuments.allSatisfy({ $0.conflict == nil }) else { return message = tr("Resolve the conflict in the open note first.") }
        // Both belong to notes of the folder that is about to close.
        await finishRecording(transcribing: false)
        await transcription.cancelAll()
        await saveNow()
        do {
            let path = url.path(percentEncoded: false)
            // Another folder is only used here, and the core already compares a file before writing it.
            let access = FileAccess(folder: url, coordinates: FileManager.default.isUbiquitousItem(at: url)) { [weak self] in Task { await self?.refresh() } }
            try await connect(to: url, data: try Self.dataFolder(for: url), access: access)
            terminals.forEach { $0.stop() }
            (terminals, terminal, session) = ([], nil, nil)
            (place, panel, changes) = (.all, nil, [])
            UserDefaults.standard.set(path, forKey: Preference.vault)
            watcher = FolderWatcher(folder: path) { [weak self] in Task { await self?.refresh() } }
            await reload()
            await followSync()
            if let first = allNotes.filter(\.readable).max(by: { $0.modifiedMs < $1.modifiedMs }) { await show(first.path) }
            await updateGit()
            await encrypted.start()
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

    private var beforeSettings = Place.all
    var settingsPart = SettingsView.Part.general

    func openSettings(_ part: SettingsView.Part = .general) {
        settingsPart = part
        guard place != .settings else { return }
        (beforeSettings, place) = (place, .settings)
    }

    func closeSettings() { place = beforeSettings }

    var visibleNotes: [NoteSummary] {
        switch place {
        case .all, .today, .calendar, .graph, .board, .trash, .settings: allNotes
        case .folder(let folder): notes.filter { !$0.board && $0.path.hasPrefix(folder + "/") }
        case .tag(let tag): notes.filter { !$0.board && $0.has(tag: tag) }
        }
    }

    // MARK: Several notes

    var selectedNotes: [String] { visibleNotes.map(\.path).filter(selection.contains) }

    /// A click in the list: on its own it opens the note, with ⌘ it adds or removes it, with ⇧ it takes all up to it.
    func choose(_ path: String, adding: Bool, range: Bool) async {
        guard adding || range else {
            (selection, anchor) = ([], path)
            return await show(path)
        }
        let all = visibleNotes.map(\.path)
        let start = anchor.flatMap { all.contains($0) ? $0 : nil } ?? document?.path
        var chosen = selection
        if chosen.isEmpty, let open = document?.path, all.contains(open) { chosen = [open] }
        if range, let start, let from = all.firstIndex(of: start), let to = all.firstIndex(of: path) {
            chosen = Set(all[min(from, to)...max(from, to)])
            anchor = start
        } else {
            if chosen.remove(path) == nil { chosen.insert(path) }
            anchor = path
        }
        // One note is not a selection, only the note itself.
        selection = chosen.count > 1 ? chosen : []
    }

    func endSelection() { selection = [] }

    /// What an action from the menu of this note is about.
    func targets(of path: String) -> [String] { selection.contains(path) ? selectedNotes : [path] }

    func copyAddress(of path: String) async {
        guard let address = await address(of: path) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(address, forType: .string)
        message = tr("The link is copied. It opens this note from any app on this Mac.")
    }

    override func present(_ path: String) async {
        if !place.hasList, !place.showsNotesBeside { place = .all }
        await show(path)
    }

    func showMeeting(_ path: String) async { await show(path) }

    // MARK: The open note

    override func show(_ path: String) async {
        if notes.contains(where: { $0.path == path && $0.board }) { return place = .board(path) }
        if place.showsNotesBeside {
            // Another note in the same panel did not come from that card.
            if noteBeside { growsFrom = nil }
            (noteBeside, panel) = (true, nil)
        }
        file = nil
        await super.show(path)
        if document?.path != path, waiting.contains(path) { message = tr("“\(Self.title(of: path))” is being downloaded. Open it again in a moment.") }
    }

    private func openBoard(_ path: String) async {
        guard board?.path != path else { return }
        await saveNow()
        if let board, board.conflict != nil {
            place = .board(board.path)
            return message = tr("Resolve the conflict in this board first.")
        }
        let text = await attempt(.reading(path)) { try $0.read(path: path) }
        guard place == .board(path) else { return }
        if let text { board = Document(path: path, text: text) } else { place = .all }
    }

    override func closeBoard() {
        super.closeBoard()
        if case .board = place { place = .all }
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

    override func moved(_ path: String, to new: String) {
        if place == .board(path) { place = .board(new) }
        if file == path { file = new }
        recorder.noteMoved(from: path, to: new)
        transcription.noteMoved(from: path, to: new)
    }

    override func updateInfo() async {
        await super.updateInfo()
        await updateRecordings()
    }

    override func refresh() async {
        await super.refresh()
        if session != nil { await updateChanges() }
    }

    /// A new note in the chosen folder, from the template of the folder when none is named.
    func create(title: String = tr("Untitled"), template: String? = nil) async {
        let folder = if case .folder(let folder) = place { folder } else { "" }
        let (start, standard) = (template.map { NewNote.fromTemplate(path: $0) } ?? .ofFolder, Self.addsStandardProperties)
        guard let path = await attempt(.writing([folder]), { try $0.createNote(folder: folder, title: title, start: start, standard: standard) }) else { return }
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

    func setTemplate(_ template: String?, of folder: String) async {
        await saveNow()
        let changed = folderTemplates.filter { $0.folder == folder }.map(\.template) + [template].compactMap(\.self)
        await attempt(.writing(changed)) { try $0.setFolderTemplate(folder: folder, template: template) }
        for document in openDocuments { await reloadDocument(document) }
        await reload()
    }

    /// Makes a template for a folder and opens it.
    func createTemplate(for folder: String) async {
        let title = folder.isEmpty ? tr("New note") : Self.title(of: folder)
        guard let path = await attempt(.writing(["templates"]), { try $0.createNote(folder: "templates", title: title, start: .empty, standard: false) }) else { return }
        await setTemplate(path, of: folder)
        place = .folder("templates")
        await show(path)
        editor.focus()
    }

    /// `source` is the file with the link when it is not the open note.
    func open(_ target: LinkTarget, from source: String? = nil) async {
        guard let from = source ?? document?.path, let vault else { return }
        if !target.wiki, let url = URL(string: target.name), let scheme = url.scheme {
            // A note may come from anyone, so it can only open web pages, mail and other notes.
            if scheme.lowercased() == "noter" { return await open(address: target.name) }
            if ["http", "https", "mailto"].contains(scheme.lowercased()) { NSWorkspace.shared.open(url) }
            return
        }
        guard let found = await attempt({ try $0.resolveLink(from: from, target: target.name, wiki: target.wiki) }) else { return }
        if let found, found.lowercased().hasSuffix(".md") {
            await show(found)
        } else if let found, target.isSound {
            listen(to: found, from: target.moment)
        } else if let found {
            let file = vault.appending(path: found)
            let isDocument = UTType(filenameExtension: file.pathExtension).map { $0.conforms(to: .image) || $0.conforms(to: .pdf) } == true
            isDocument ? _ = NSWorkspace.shared.open(file) : NSWorkspace.shared.activateFileViewerSelecting([file])
        } else if target.wiki {
            await create(title: target.name)
        } else {
            message = tr("There is no such file: \(target.name)")
        }
    }

    // MARK: Pictures

    func attach(_ name: String, _ data: Data) async {
        if let link = await addAttachment(name, data) { editor.insert(link + "\n") }
    }

    func restore(_ item: TrashItem) async {
        guard let path = await putBack(item) else { return }
        if path.hasSuffix(".md") {
            place = .all
            await show(path)
        }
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

    /// Whether the notes leave this Mac in a way that Noter runs itself.
    var syncs: Bool { git?.connected == true || encrypted.isOn }

    func syncEverything() async {
        if git?.connected == true { await sync() }
        await encrypted.sync()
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
        await reloadAll()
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
        guard document?.conflict == nil else { return message = tr("Resolve the conflict in this note first.") }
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

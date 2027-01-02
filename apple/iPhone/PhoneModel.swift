import NoterCore
import Observation
import UIKit
import UniformTypeIdentifiers

/// The path of an open note or board. The screens keep it, so a new name does not close them.
@Observable
final class FilePlace: Hashable {
    fileprivate(set) var path: String
    /// The name is written first in a note that was just made.
    let isNew: Bool

    init(_ path: String, isNew: Bool = false) { (self.path, self.isNew) = (path, isNew) }

    nonisolated static func == (left: FilePlace, right: FilePlace) -> Bool { left === right }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// What the iPhone app adds to the notes: tabs, screens on top of them, and the folder it may use.
@Observable
final class PhoneModel: NotesModel, MeetingModel {
    enum Tab: Hashable { case today, calendar, notes, boards }
    enum Screen: Hashable { case note(FilePlace), board(FilePlace), all, folder(String), tag(String), trash, graph(around: FilePlace?) }
    enum Phase: Equatable { case starting, welcome, ready }

    private(set) var phase = Phase.starting
    /// Why the last folder could not be opened.
    private(set) var folderProblem: String?
    var tab = Tab.today
    var today: [Screen] = []
    var calendar: [Screen] = []
    var library: [Screen] = []
    var boardScreens: [Screen] = []
    var showsSettings = false
    var addsTask = false
    /// The page of the settings about recording is open.
    var showsRecordingSettings = false
    /// A file next to the notes, shown by the system.
    var preview: URL?

    @ObservationIgnored let store: VaultStore
    @ObservationIgnored let recorder: Recorder
    @ObservationIgnored let speech: SpeechSettings
    @ObservationIgnored let language: LanguageSettings
    @ObservationIgnored let transcription: Transcription
    var recordingWish: RecordingWish?
    /// Shared with the extensions. Tests and copies without the App Group have none.
    @ObservationIgnored let group: AppGroup?
    @ObservationIgnored var isFiling = false
    @ObservationIgnored var finishingRecording: Task<Void, Never>?

    @ObservationIgnored private let versions: any VersionSource

    init(store: VaultStore = VaultStore(), versions: any VersionSource = SystemVersions(), events: Events = Events(source: SystemEventSource()),
         recorder: Recorder = Recorder(capture: SystemAudioCapture()), speech: SpeechSettings = SpeechSettings(), language: LanguageSettings = LanguageSettings(), services: Transcription.Services? = nil, group: AppGroup? = nil) {
        self.group = group
        (self.store, self.versions, self.recorder, self.speech, self.language) = (store, versions, recorder, speech, language)
        transcription = Transcription(services: services ?? Transcription.Services(transcriber: speech.transcriber, summariser: {
            guard speech.summarises else { return nil }
            let writer = try language.writer(speech.accounts)
            return { try await writer($0, day: $1) }
        }))
        super.init(events: events)
        transcription.change = { [weak self] note, edit in await self?.change(note, edit) ?? false }
    }

    // MARK: The folder

    override func openLast() async {
        guard phase == .starting else { return }
        await open { try await store.reopen() }
    }

    /// A folder on this iPhone, which the Files app shows too.
    func createFolder() async { await start { [store] in try store.create(tr("Notes")) } }

    /// The folder of Noter in iCloud Drive.
    func openCloud() async { await start { [store] in try await store.openCloud() } }

    private func start(_ find: () async throws -> VaultStore.Opened) async {
        await saveNow()
        guard openDocuments.allSatisfy({ $0.conflict == nil }) else { return message = tr("Resolve the conflict in the open note first.") }
        let isFirst = phase == .welcome
        await open(find)
        // Notes from another device need no lesson, and they may still be on their way.
        guard isFirst, phase == .ready, store.place == .phone, notes.isEmpty, folders.isEmpty else { return }
        _ = await newNote(in: "", title: tr("Start here"), text: Self.firstNote)
    }

    /// Every line works: the reader learns by touching and changing it.
    static var firstNote: String {
        [
            tr("Tap anywhere and write. Noter saves by itself."), "",
            "- [ ] " + tr("Tick this box"),
            "- [ ] " + tr("Type / on an empty line to insert a table, a date or a picture"),
            "- [ ] " + tr("Write @tomorrow and a space in a task, and it shows up in Today"),
            "- [ ] " + tr("Hold the home screen to add the widget of Noter"), "",
            tr("Link notes with two square brackets, like [[Ideas]]. Mark a subject with a #tag."), "",
            tr("This note is an ordinary file. Delete it when you no longer need it."), "",
        ].joined(separator: "\n")
    }

    func choose(_ url: URL) async {
        await saveNow()
        guard openDocuments.allSatisfy({ $0.conflict == nil }) else { return message = tr("Resolve the conflict in the open note first.") }
        await open { try store.choose(url) }
    }

    private func open(_ find: () async throws -> VaultStore.Opened?) async {
        var found: VaultStore.Opened?
        do {
            found = try await find()
            guard let found else { return phase = .welcome }
            // Both belong to notes of the folder that is about to close.
            await finishRecording(transcribing: false)
            await transcription.cancelAll()
            await saveNow()
            let access = FileAccess(folder: found.url, coordinates: true, versions: versions) { [weak self] in Task { await self?.refresh() } }
            try await connect(to: found.url, data: found.data, access: access)
            store.keep(found)
            (today, calendar, library, boardScreens, folderProblem, message) = ([], [], [], [], nil, nil)
            phase = .ready
            await reload()
            await followSync()
            await encrypted.start()
            await recoverRecordings()
            await fileInbox()
            await publish()
        } catch {
            found.map(store.giveBack)
            if vault != nil { return message = Self.explain(error) }
            (phase, folderProblem) = (.welcome, Self.explain(error))
        }
    }

    private static func explain(_ error: any Error) -> String {
        switch error {
        case VaultStore.Problem.noCloud: tr("iCloud Drive is not available. Sign in to iCloud in the Settings of the iPhone and turn on iCloud Drive, for Noter too.")
        case VaultStore.Problem.notAllowed, CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile:
            tr("The folder cannot be opened. It may have been moved or removed. Choose it again.")
        case NoterError.Io(let detail): tr("File error: \(detail)")
        case NoterError.Storage(let detail): tr("Database error on this iPhone: \(detail)")
        default: error.localizedDescription
        }
    }

    // MARK: Leaving and coming back

    /// A presenter of a suspended app would make other apps wait, so it is only there while Noter is on screen.
    func pause() async {
        encrypted.rest()
        await withMoreTime {
            await saveNow()
            await publish()
            // Back on screen before the save was done.
            if UIApplication.shared.applicationState == .background { access?.stop() }
        }
    }

    /// Asks iOS not to stop Noter in the background before the work is done. It gives about half a minute.
    private func withMoreTime(_ work: () async -> Void) async {
        let time = BackgroundTime()
        await work()
        time.end()
    }

    func resume() async {
        guard phase == .ready else { return }
        access?.start()
        await refresh()
        await fileInbox()
        encrypted.wake()
        if reminders.problem != nil { await updateReminders() }
        if events.isOn { events.refresh() }
    }

    /// From a widget, which may also start the app.
    func start(_ thing: QuickStart) async {
        await prepare()
        guard phase == .ready else { return }
        showsSettings = false
        switch thing {
        case .task: (tab, addsTask) = (.today, true)
        case .note:
            (tab, library) = (.notes, [])
            await create()
        }
    }

    func control(_ action: RecordingAction) async {
        switch action {
        case .pause: await recorder.pause()
        case .resume: await recorder.resume()
        case .stop: await stopRecording()
        }
    }

    // MARK: Recording

    func copyAddress(of path: String) async {
        guard let address = await address(of: path) else { return }
        UIPasteboard.general.string = address
        message = tr("The link is copied. It opens this note from any app on this iPhone.")
    }

    func showMeeting(_ path: String) async { push(path) }

    func stopRecording() async {
        await withMoreTime {
            await finishRecording()
            await transcription.finish()
        }
    }

    override func reload() async {
        await super.reload()
        // A shortcut changes notes while no screen is open.
        if UIApplication.shared.applicationState == .background { await publish() }
    }

    override func updateInfo() async {
        await super.updateInfo()
        await updateRecordings()
    }

    /// Playing would take the sound away from the microphone.
    override func attemptPlayback(_ action: (Playback) throws -> Void) {
        guard !recorder.isActive else { return message = tr("You can listen when the recording has ended.") }
        super.attemptPlayback(action)
    }

    func openRecordingSettings() { (showsRecordingSettings, showsSettings) = (true, true) }

    // MARK: Pictures

    /// Copies pictures into the notes and returns the lines that show them, or nil when none could be copied.
    func attach(_ pictures: [NewPicture]) async -> String? {
        var lines: [String] = []
        for picture in pictures { if let line = await addAttachment(picture.name, picture.data) { lines.append(line) } }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    // MARK: Screens

    override func present(_ path: String) async {
        tab = .notes
        library = []
        push(path)
    }

    var screens: [Screen] {
        get { switch tab { case .today: today; case .calendar: calendar; case .notes: library; case .boards: boardScreens } }
        set { switch tab { case .today: today = newValue; case .calendar: calendar = newValue; case .notes: library = newValue; case .boards: boardScreens = newValue } }
    }

    func push(_ path: String, isNew: Bool = false) {
        let place = FilePlace(path, isNew: isNew)
        screens.append(notes.contains { $0.path == path && $0.board } ? .board(place) : .note(place))
    }

    override func moved(_ path: String, to new: String) {
        recorder.noteMoved(from: path, to: new)
        transcription.noteMoved(from: path, to: new)
        for screen in today + calendar + library + boardScreens {
            switch screen {
            case .note(let place), .board(let place), .graph(let place?): if place.path == path { place.path = new }
            case .all, .folder, .tag, .trash, .graph(nil): break
            }
        }
    }

    func openBoard(_ path: String) async {
        guard board?.path != path else { return }
        await saveNow()
        guard board?.conflict == nil else { return message = tr("Resolve the conflict in this board first.") }
        guard let text = await attempt(.reading(path), { try $0.read(path: path) }) else { return }
        board = Document(path: path, text: text)
    }

    /// A new note in the folder on screen, from the template of that folder.
    func create(title: String = tr("Untitled")) async {
        let folder = if case .folder(let folder) = screens.last { folder } else { "" }
        let standard = Self.addsStandardProperties
        guard let path = await attempt(.writing([folder]), { try $0.createNote(folder: folder, title: title, start: .ofFolder, standard: standard) }) else { return }
        await reload()
        push(path, isNew: true)
    }

    func createBoard(_ name: String) async { if let path = await newBoard(name) { push(path) } }

    /// `source` is the file with the link.
    func open(_ target: LinkTarget, from source: String) async {
        if !target.wiki, let url = URL(string: target.name), let scheme = url.scheme {
            // A note may come from anyone, so it can only open web pages, mail and other notes.
            if scheme.lowercased() == "noter" { return await open(address: target.name) }
            if ["http", "https", "mailto"].contains(scheme.lowercased()) { await UIApplication.shared.open(url) }
            return
        }
        guard let vault, let found = await attempt({ try $0.resolveLink(from: source, target: target.name, wiki: target.wiki) }) else { return }
        if let found, found.lowercased().hasSuffix(".md") {
            push(found)
        } else if let found, target.isSound {
            listen(to: found, from: target.moment)
        } else if let found {
            preview = vault.appending(path: found)
        } else if target.wiki {
            await create(title: target.name)
        } else {
            message = tr("There is no such file: \(target.name)")
        }
    }

    func openMeetingNote(for event: CalendarEvent) async {
        if let path = meetingNote(for: event) { return push(path) }
        if let path = await newMeetingNote(for: event) { push(path) }
    }

    /// Notes with a tag or one below it.
    func notes(tagged tag: String) -> [NoteSummary] { notes.filter { !$0.board && $0.has(tag: tag) } }
}

private final class BackgroundTime {
    private var task = UIBackgroundTaskIdentifier.invalid

    init() { task = UIApplication.shared.beginBackgroundTask { [weak self] in MainActor.assumeIsolated { self?.end() } } }

    func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}

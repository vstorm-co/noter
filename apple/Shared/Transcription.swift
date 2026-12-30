import Foundation
import Observation

/// Which service writes transcripts, and what it needs.
@Observable
final class SpeechSettings {
    private static let serviceKey = "speechService"
    private static let automaticKey = "transcribeAfterRecording"
    private static let summaryKey = "meetingSummary"

    private(set) var service: SpeechService
    /// Transcribe as soon as a recording ends.
    private(set) var isAutomatic: Bool
    private(set) var summarises: Bool
    /// Services with a key. The keys themselves are read only when they are used.
    private(set) var withKey: Set<SpeechService> = []
    private(set) var keyProblem: String?
    let download: ModelDownload
    @ObservationIgnored private let keys: any KeyStore
    @ObservationIgnored private let defaults: UserDefaults

    init(keys: any KeyStore = Keychain(), model: any LocalSpeechModel = ParakeetModel(), defaults: UserDefaults = .standard) {
        (self.keys, self.defaults) = (keys, defaults)
        download = ModelDownload(model: model)
        service = defaults.string(forKey: Self.serviceKey).flatMap(SpeechService.init) ?? .local
        isAutomatic = defaults.object(forKey: Self.automaticKey) as? Bool ?? true
        summarises = defaults.bool(forKey: Self.summaryKey)
    }

    func use(_ service: SpeechService) {
        self.service = service
        defaults.set(service.rawValue, forKey: Self.serviceKey)
    }

    func transcribeAutomatically(_ on: Bool) {
        isAutomatic = on
        defaults.set(on, forKey: Self.automaticKey)
    }

    func summarise(_ on: Bool) {
        summarises = on
        defaults.set(on, forKey: Self.summaryKey)
    }

    /// Asked only by the settings, which show it.
    func findKeys() {
        attempt { withKey = Set(try [SpeechService.openAI, .elevenLabs].filter { try keys.hasKey(named: $0.rawValue) }) }
    }

    func save(key: String?, for service: SpeechService) {
        let key = key?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key != "" else { return }
        attempt {
            try keys.save(key, named: service.rawValue)
            if key == nil { withKey.remove(service) } else { withKey.insert(service) }
        }
    }

    private func attempt(_ work: () throws -> Void) {
        do {
            try work()
            keyProblem = nil
        } catch { keyProblem = error.localizedDescription }
    }

    private func key(for service: SpeechService) throws -> String {
        guard let key = try keys.key(named: service.rawValue) else { throw SpeechProblem.noKey(service) }
        return key
    }

    func transcriber() async throws -> any Transcriber {
        switch service {
        case .local: PieceTranscriber(engine: try await download.model.engine())
        case .openAI: PieceTranscriber(engine: OpenAISpeech(key: try key(for: .openAI)))
        case .elevenLabs: ElevenLabsSpeech(key: try key(for: .elevenLabs))
        }
    }

    /// Nil when the user does not want summaries.
    func summariser() throws -> (@Sendable ([Speech]) async throws -> MeetingSummary)? {
        guard summarises else { return nil }
        let summary = OpenAISummary(key: try key(for: .openAI))
        return { try await summary($0) }
    }
}

/// Turns recordings of notes into text, one after another.
@Observable
final class Transcription {
    struct Job: Equatable {
        /// The name of the file, as the note links to it.
        let recording: String
        let audio: URL
        var note: String
        /// Kept when only the summary failed, so that trying again does not pay for the transcript twice.
        var speeches: [Speech]?
    }
    enum State: Equatable { case idle, transcribing(Double), summarising, failed(String, inSettings: Bool) }

    /// How it reaches a service. Replaced in tests.
    struct Services {
        var transcriber: () async throws -> any Transcriber
        var summariser: () throws -> (@Sendable ([Speech]) async throws -> MeetingSummary)?
    }

    private(set) var state = State.idle
    private(set) var job: Job?
    private var waiting: [Job] = []
    @ObservationIgnored private let services: Services
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Changes the note and says whether it worked.
    @ObservationIgnored var change: (_ note: String, _ edit: @escaping @Sendable (String) -> String) async -> Bool = { _, _ in false }

    init(services: Services) { self.services = services }

    func isBusy(with recording: String) -> Bool { ([job].compactMap(\.self) + waiting).contains { $0.recording == recording } && !hasFailed }
    private var hasFailed: Bool { if case .failed = state { true } else { false } }

    func add(_ job: Job) {
        // A failed one gives way: its note still offers to try again.
        if hasFailed { dismiss() }
        waiting.append(job)
        if task == nil { next() }
    }

    func tryAgain() {
        guard hasFailed, let job else { return }
        waiting.insert(job, at: 0)
        next()
    }

    /// Gives up the failed one and goes on with those behind it.
    func dismiss() { if hasFailed { next() } }

    /// Stops the current one. The recording and what is already in the note stay.
    func cancel() { task?.cancel() }

    /// Before another folder is opened: these notes are not in it.
    func cancelAll() async {
        waiting = []
        task?.cancel()
        await task?.value
        dismiss()
    }

    func finish() async { while let task { await task.value } }

    func noteMoved(from old: String, to new: String) {
        if job?.note == old { job?.note = new }
        for index in waiting.indices where waiting[index].note == old { waiting[index].note = new }
    }

    private func next() {
        guard !waiting.isEmpty else {
            (task, state, job) = (nil, .idle, nil)
            return
        }
        job = waiting.removeFirst()
        state = .transcribing(0)
        task = Task {
            do {
                try await work()
                next()
            } catch {
                if Task.isCancelled || error is CancellationError { return next() }
                state = .failed(error.localizedDescription, inSettings: (error as? SpeechProblem)?.isAboutSettings == true)
                task = nil
                // The others wait for the user too: most problems would stop them in the same way.
            }
        }
    }

    private func work() async throws {
        guard let name = job?.recording, let audio = job?.audio else { return }
        if job?.speeches == nil {
            let transcriber = try await services.transcriber()
            let speeches = try await transcriber.transcribe(audio) { [weak self] part in Task { @MainActor in self?.show(part, of: name) } }
            try Task.checkCancellation()
            try await write { RecordingText.adding(transcript: speeches, of: name, to: $0) }
            job?.speeches = speeches
        }
        guard let speeches = job?.speeches, let summariser = try services.summariser() else { return }
        state = .summarising
        let summary = try await summariser(speeches)
        try Task.checkCancellation()
        try await write { RecordingText.adding(summary: summary, of: name, to: $0) }
    }

    /// The note is looked up at the last moment, because it may have been renamed in the meantime.
    private func write(_ edit: @escaping @Sendable (String) -> String) async throws {
        guard let note = job?.note, await change(note, edit) else { throw SpeechProblem.noteNotChanged }
    }

    private func show(_ part: Double, of name: String) {
        if case .transcribing(let shown) = state, job?.recording == name, part > shown { state = .transcribing(part) }
    }
}

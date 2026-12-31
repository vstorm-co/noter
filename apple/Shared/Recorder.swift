import Foundation
import Observation

/// What a recording measured since it was last asked.
nonisolated struct AudioMeter: Equatable, Sendable {
    /// Sound written so far, without pauses.
    var seconds: TimeInterval = 0
    /// The loudest sample, from 0 to 1.
    var microphone: Float = 0
    /// Nil when only the microphone is recorded.
    var mac: Float?
    /// The microphone was unplugged and no other one could be started yet.
    var microphoneLost = false
    /// The sound of the Mac could not be started again after the speakers changed.
    var macLost = false
    /// A phone call or another app has the microphone. The time stands still until it is free.
    var interrupted = false
    /// Why nothing more can be written, for example a full disk.
    var failure: String?
}

/// What Noter needs from the microphone and the sound of the Mac.
protocol AudioCapture: AnyObject {
    /// Asks the user only the first time.
    func isAllowed() async -> Bool
    /// Writes into `file` until `stop`; what is written survives a crash. Throws when the microphone does not start.
    /// Without the sound of the Mac it goes on with the microphone and returns the reason.
    func start(into file: URL, from sources: AudioSources) async throws -> String?
    /// The microphone is off during a pause.
    func pause() async
    func resume() async throws
    /// Afterwards the file is complete.
    func stop() async
    func meter() -> AudioMeter
}

/// Tells silence from sound at the beginning, when a missing permission or a muted device shows.
/// Later silence is normal: somebody is only listening.
nonisolated struct SilenceWatch {
    let floor: Float
    let patience: TimeInterval
    private(set) var heard = false

    init(floor: Float, patience: TimeInterval) { (self.floor, self.patience) = (floor, patience) }

    mutating func isSilent(_ level: Float, after seconds: TimeInterval) -> Bool {
        if level > floor { heard = true }
        return !heard && seconds >= patience
    }
}

/// A recording that is not in the vault yet. It waits outside the notes, because a growing file must not be synced.
nonisolated struct RecordingDraft: Equatable, Sendable {
    private struct Details: Codable {
        var note: String?
        let started: Date
    }

    /// The name it gets in `attachments/`.
    let name: String
    let folder: URL
    let started: Date
    /// The note it belongs to.
    var note: String?

    var audio: URL { folder.appending(path: name).deletingPathExtension().appendingPathExtension("aac") }
    var finished: URL { folder.appending(path: name) }
    private var details: URL { folder.appending(path: name).deletingPathExtension().appendingPathExtension("json") }

    static func create(note: String?, in folder: URL, now: Date = .now) throws -> Self {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let draft = Self(name: RecordingText.fileName(at: now), folder: folder, started: now, note: note)
        try draft.save()
        return draft
    }

    /// Recordings that a crash left behind, the oldest first.
    static func left(in folder: URL) -> [Self] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let names = Set(files.filter { ["json", "aac"].contains($0.pathExtension) }.map { $0.deletingPathExtension().lastPathComponent })
        return names.map { name in
            let file = folder.appending(path: name + ".json")
            // The sound matters more than its details, which the same crash may have cut short.
            let details = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Details.self, from: $0) }
            let created = try? folder.appending(path: name + ".aac").resourceValues(forKeys: [.creationDateKey]).creationDate
            return Self(name: name + ".m4a", folder: folder, started: details?.started ?? created ?? .now, note: details?.note)
        }
        .sorted { $0.started < $1.started }
    }

    func save() throws {
        // Written in place: a lock belongs to the file, and a replaced file would lose it.
        try JSONEncoder().encode(Details(note: note, started: started)).write(to: details)
    }

    func delete() { for file in [audio, finished, details] { try? FileManager.default.removeItem(at: file) } }

    /// Nil while another copy of Noter records into it. The system frees the lock when that copy ends in any way.
    func lock() -> RecordingLock? { RecordingLock(details) }
}

nonisolated final class RecordingLock: Sendable {
    private let file: Int32

    init?(_ url: URL) {
        file = Darwin.open(url.path(percentEncoded: false), O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard file >= 0 else { return nil }
        guard flock(file, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(file)
            return nil
        }
    }

    deinit { Darwin.close(file) }
}

@Observable
final class Recorder {
    enum State: Equatable { case idle, starting, recording, paused, stopping }
    enum Notice: Equatable { case microphoneDenied, microphoneSilent, microphoneLost, interrupted, macSilent, macLost, macFailed(String), failed(String) }

    private static let macKey = "recordMacAudio"
    private static let inputKey = "recordingInput"
    private static let outputKey = "recordingOutput"
    private static let remindedKey = "recordingReminder"
    /// As many as fit into the bar.
    static let shownLevels = 36

    private(set) var state = State.idle
    private(set) var seconds: TimeInterval = 0
    /// Newest last.
    private(set) var levels: [Float] = []
    private(set) var notice: Notice?
    /// Whether the user has been told once to ask the other people.
    private(set) var reminded: Bool
    private(set) var recordsMacAudio: Bool
    /// The chosen devices by their lasting names; nil leaves it to the system.
    private(set) var input: String?
    private(set) var output: String?
    private(set) var draft: RecordingDraft?
    var isActive: Bool { state != .idle }
    /// Nothing is written now, whether the user or a phone call stopped it.
    var isHeld: Bool { state == .paused || notice == .interrupted }

    @ObservationIgnored private let capture: any AudioCapture
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var microphone = Recorder.microphoneWatch
    @ObservationIgnored private var mac = Recorder.macWatch
    @ObservationIgnored private var macFailure: String?
    @ObservationIgnored private var ticking: Task<Void, Never>?
    @ObservationIgnored private var lock: RecordingLock?
    @ObservationIgnored private var activity: (any NSObjectProtocol)?

    /// Even a quiet room is louder than this; a muted microphone is not.
    private static var microphoneWatch: SilenceWatch { SilenceWatch(floor: 0.0003, patience: 8) }
    /// Without permission the system gives zeros. Nobody may be speaking yet, so it waits longer.
    private static var macWatch: SilenceWatch { SilenceWatch(floor: 0.00001, patience: 15) }

    init(capture: any AudioCapture, defaults: UserDefaults = .standard) {
        (self.capture, self.defaults) = (capture, defaults)
        reminded = defaults.bool(forKey: Self.remindedKey)
        recordsMacAudio = defaults.object(forKey: Self.macKey) as? Bool ?? true
        (input, output) = (defaults.string(forKey: Self.inputKey), defaults.string(forKey: Self.outputKey))
    }

    static var canRecordMacAudio: Bool {
        #if os(macOS)
        if #available(macOS 14.4, *) { true } else { false }
        #else
        false
        #endif
    }

    func recordMacAudio(_ on: Bool) {
        recordsMacAudio = on
        defaults.set(on, forKey: Self.macKey)
    }

    func use(input: String?) {
        self.input = input
        defaults.set(input, forKey: Self.inputKey)
    }

    func use(output: String?) {
        self.output = output
        defaults.set(output, forKey: Self.outputKey)
    }

    func remind() {
        reminded = true
        defaults.set(true, forKey: Self.remindedKey)
    }

    /// Returns whether it is recording. When it is not, `notice` says why.
    func start(for note: String?, in folder: URL, now: Date = .now) async -> Bool {
        guard state == .idle else { return false }
        (state, notice, seconds, levels) = (.starting, nil, 0, [])
        (microphone, mac, macFailure) = (Self.microphoneWatch, Self.macWatch, nil)
        guard await capture.isAllowed() else { return fail(.microphoneDenied) }
        do {
            let draft = try RecordingDraft.create(note: note, in: folder, now: now)
            (self.draft, lock) = (draft, draft.lock())
            macFailure = try await capture.start(into: draft.audio, from: AudioSources(mac: recordsMacAudio && Self.canRecordMacAudio, input: input, output: output))
        } catch {
            draft?.delete()
            (draft, lock) = (nil, nil)
            return fail(.failed(error.localizedDescription))
        }
        notice = macFailure.map(Notice.macFailed)
        state = .recording
        // An idle Mac would fall asleep in the middle of a meeting.
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Recording")
        tick()
        ticking = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                if !Task.isCancelled { self?.tick() }
            }
        }
        return true
    }

    private func fail(_ notice: Notice) -> Bool {
        (state, self.notice) = (.idle, notice)
        return false
    }

    func pause() async {
        guard state == .recording else { return }
        state = .paused
        await capture.pause()
    }

    func resume() async {
        guard isHeld else { return }
        do {
            try await capture.resume()
            // Stopped in the meantime.
            guard isHeld else { return }
            (state, notice) = (.recording, macFailure.map(Notice.macFailed))
        } catch {
            notice = .failed(error.localizedDescription)
        }
    }

    /// Ends the file. The caller moves it into the vault and then deletes the draft.
    func stop() async -> RecordingDraft? {
        // The microphone needs a moment, and what it then starts would have nobody to end it.
        while state == .starting { try? await Task.sleep(for: .milliseconds(50)) }
        guard state == .recording || state == .paused else { return nil }
        state = .stopping
        ticking?.cancel()
        await capture.stop()
        if let failure = capture.meter().failure { notice = .failed(failure) } else { notice = nil }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        let ended = draft
        (draft, lock, activity, ticking, state) = (nil, nil, nil, nil, .idle)
        return ended
    }

    func dismissNotice() { notice = nil }

    /// A note can be renamed while it is recorded.
    func noteMoved(from old: String, to new: String) { if draft?.note == old { assign(note: new) } }

    func assign(note: String) {
        draft?.note = note
        // Only matters after a crash, and then the recording gets a note of its own.
        try? draft?.save()
    }

    func tick() {
        guard state == .recording else { return }
        let meter = capture.meter()
        seconds = meter.seconds
        levels = (levels + [max(meter.microphone, meter.mac ?? 0)]).suffix(Self.shownLevels)
        let quiet = microphone.isSilent(meter.microphone, after: seconds)
        let quietMac = meter.mac.map { mac.isSilent($0, after: seconds) } ?? false
        let new: Notice? = if let failure = meter.failure { .failed(failure) } else if meter.interrupted { .interrupted } else if meter.microphoneLost { .microphoneLost } else if meter.macLost { .macLost } else if quiet { .microphoneSilent } else if quietMac { .macSilent } else { macFailure.map(Notice.macFailed) }
        if new != notice { notice = new }
    }
}

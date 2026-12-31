import AVFoundation
import Foundation
import NoterCore
import Testing
import UIKit
@testable import NoterPhone

/// A microphone made of numbers: a quiet tone for as long as it runs.
nonisolated private final class FakeMicrophone: Microphone, @unchecked Sendable {
    private let timer: any DispatchSourceTimer
    let isRunning = true

    init(_ samples: SampleQueue) {
        timer = DispatchSource.makeTimerSource()
        timer.schedule(deadline: .now(), repeating: 0.02)
        timer.setEventHandler {
            var tone = (0..<960).map { (frame: Int) -> Float in Float(sin(Double(frame) * 0.0654)) * 0.3 }
            tone.withUnsafeMutableBytes { bytes in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
                samples.add(UnsafeMutableAudioBufferListPointer(&list), rate: 48_000)
            }
        }
        timer.resume()
    }

    func stop() { timer.cancel() }
}

nonisolated private final class Desk: @unchecked Sendable {
    struct Taken: Error {}
    private let lock = NSLock()
    private var taken = false
    var isTaken: Bool { get { lock.withLock { taken } } set { lock.withLock { taken = newValue } } }
}

nonisolated private struct NoKeys: KeyStore {
    func hasKey(named name: String) throws -> Bool { false }
    func key(named name: String) throws -> String? { nil }
    func save(_ key: String?, named name: String) throws {}
}

nonisolated private struct NoModel: LocalSpeechModel {
    let isInstalled = false
    let facts = SpeechModelFacts(id: "none", name: "None", maker: "", licence: "", size: 1, accuracy: 1, languages: "", goodFor: "")
    func download(_ progress: @escaping @Sendable (Double) -> Void) async throws {}
    func delete() throws {}
    func engine() async throws -> any SpeechEngine { throw SpeechProblem.noModel }
}

nonisolated private struct FakeTranscriber: Transcriber {
    func transcribe(_ recording: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [Speech] { [Speech(start: 0, end: 1, text: "Dzień dobry")] }
}

@Suite(.serialized) @MainActor struct RecordingTests {
    private func call(_ type: AVAudioSession.InterruptionType) {
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [AVAudioSessionInterruptionTypeKey: type.rawValue])
    }

    private func model(at place: Place, desk: Desk = Desk()) async -> PhoneModel {
        let capture = SystemAudioCapture { samples, _, _ in
            if desk.isTaken { throw Desk.Taken() }
            return FakeMicrophone(samples)
        }
        let recorder = Recorder(capture: Allowed(capture), defaults: place.defaults)
        let speech = SpeechSettings(keys: NoKeys(), models: [NoModel()], defaults: place.defaults)
        let model = PhoneModel(store: place.store(), recorder: recorder, speech: speech, services: .init(transcriber: { FakeTranscriber() }, summariser: { nil }))
        await model.choose(place.elsewhere)
        return model
    }

    /// The simulator has nobody to press Allow.
    private final class Allowed: AudioCapture {
        let capture: SystemAudioCapture
        init(_ capture: SystemAudioCapture) { self.capture = capture }
        func isAllowed() async -> Bool { true }
        func start(into file: URL, from sources: AudioSources) async throws -> String? { try await capture.start(into: file, from: sources) }
        func pause() async { await capture.pause() }
        func resume() async throws { try await capture.resume() }
        func stop() async { await capture.stop() }
        func meter() -> AudioMeter { capture.meter() }
    }

    private final class FakeDisplay: RecordingDisplay {
        var shown: [RecordingAttributes.ContentState.Phase?] = []
        func show(_ state: RecordingAttributes.ContentState?) async { shown.append(state?.phase) }
    }

    @Test func theLockedScreenFollowsTheRecording() async throws {
        let place = try Place()
        defer { place.remove() }
        let model = await model(at: place), display = FakeDisplay()
        let activity = RecordingActivity(recorder: model.recorder, display: display)
        model.recorder.remind()
        await model.record()
        try await eventually { display.shown == [nil, .recording] }
        await model.control(.pause)
        try await eventually { display.shown.last == .paused }
        await model.control(.resume)
        try await eventually { display.shown.last == .recording }
        call(.began)
        try await eventually { display.shown.last == .interrupted }
        await model.control(.stop)
        try await eventually { display.shown == [nil, .recording, .paused, .recording, .interrupted, nil] }
        withExtendedLifetime(activity) {}
    }

    @Test func aRecordingWaitsForTheReminderAndEndsInItsNote() async throws {
        let place = try Place(["Plan.md": "Przed\n"])
        defer { place.remove() }
        let model = await model(at: place)
        await model.show("Plan.md")
        await model.record(in: "Plan.md")
        #expect(!model.recorder.isActive)
        await model.start(try #require(model.recordingWish))
        #expect(model.recorder.state == .recording)
        try await eventually { model.recorder.seconds > 0.4 }
        // The sound of the note would take the microphone away.
        model.togglePlayback()
        #expect(model.message != nil)
        await model.stopRecording()
        let note = try place.text("Plan.md")
        #expect(note.hasPrefix("Przed\n\n## ") && note.contains(".m4a]]") && note.contains("**0:00** Dzień dobry"))
        let files = try FileManager.default.contentsOfDirectory(at: place.elsewhere.appending(path: "attachments"), includingPropertiesForKeys: nil)
        let sound = try AVAudioFile(forReading: try #require(files.first))
        #expect(files.count == 1 && sound.processingFormat.channelCount == 1 && sound.length > 8_000)
        #expect(model.recordingsToTranscribe.isEmpty)
    }

    @Test func aPhoneCallHoldsTheRecordingUntilTheMicrophoneIsFree() async throws {
        let place = try Place()
        defer { place.remove() }
        let desk = Desk(), model = await model(at: place, desk: desk)
        model.recorder.remind()
        await model.record()
        guard case .note(let note) = model.screens.last else { Issue.record("no note for the meeting"); return }
        #expect(note.path.hasPrefix(tr("Meetings") + "/"))
        try await eventually { model.recorder.seconds > 0.3 }

        desk.isTaken = true
        call(.began)
        try await eventually { model.recorder.notice == .interrupted }
        #expect(model.recorder.isHeld)
        let held = model.recorder.seconds
        // The call is over, but iOS does not give the microphone to an app in the background.
        call(.ended)
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.recorder.notice == .interrupted && model.recorder.seconds == held)

        desk.isTaken = false
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await eventually { model.recorder.notice == nil && model.recorder.seconds > held + 0.2 }
        await model.stopRecording()
        #expect(try place.text(note.path).contains(".m4a]]"))
    }

    @Test func aPauseOfTheUserOutlivesACall() async throws {
        let place = try Place()
        defer { place.remove() }
        let model = await model(at: place)
        model.recorder.remind()
        await model.record()
        try await eventually { model.recorder.seconds > 0.2 }
        await model.recorder.pause()
        let held = model.recorder.seconds
        call(.began)
        call(.ended)
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.recorder.state == .paused && model.recorder.seconds == held)
        await model.recorder.resume()
        try await eventually { model.recorder.seconds > held + 0.2 }
        await model.stopRecording()
    }

    @Test func aRecordingCutOffByACrashIsInItsNoteAfterwards() async throws {
        let place = try Place(["Plan.md": "Przed\n"])
        defer { place.remove() }
        let first = await model(at: place)
        let folder = try #require(first.data).appending(path: "recordings")
        let draft = try RecordingDraft.create(note: "Plan.md", in: folder)
        do {
            let file = try RecordingFile(draft.audio, channels: 1)
            try file.write([[Float](repeating: 0.1, count: 48_000)])
        }
        let second = await model(at: place)
        #expect(try place.text("Plan.md").contains("![[\(draft.name)]]"))
        #expect(second.message != nil && RecordingDraft.left(in: folder).isEmpty)
    }
}

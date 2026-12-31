import AVFoundation
import Foundation
import NoterCore
import Testing
@testable import Noter

/// Sound made of numbers: a tone in the given parts of each channel, silence elsewhere.
nonisolated func writeTone(to url: URL, seconds: Double, channels: [[ClosedRange<Double>]]) throws {
    let file = try RecordingFile(url, channels: channels.count)
    let rate = RecordingFile.rate
    // In parts, as a recording is written.
    for start in stride(from: 0, to: Int(seconds * rate), by: 4_800) {
        try file.write(channels.map { parts in
            (start..<min(start + 4_800, Int(seconds * rate))).map { frame in
                let time = Double(frame) / rate
                return parts.contains { $0.contains(time) } ? Float(sin(time * 440 * 2 * .pi)) * 0.3 : 0
            }
        })
    }
}

final class FakeCapture: AudioCapture {
    var allowed = true
    var startError: (any Error)?
    var macProblem: String?
    var next = AudioMeter()
    private(set) var sources: AudioSources?
    private(set) var calls: [String] = []

    func isAllowed() async -> Bool { allowed }
    func start(into file: URL, from sources: AudioSources) async throws -> String? {
        calls.append("start")
        self.sources = sources
        if let startError { throw startError }
        try writeTone(to: file, seconds: 3, channels: [[0.5...1], [1.5...2.5]])
        return macProblem
    }
    func pause() async { calls.append("pause") }
    func resume() async throws { calls.append("resume") }
    func stop() async { calls.append("stop") }
    func meter() -> AudioMeter { next }
}

nonisolated final class FakeKeys: KeyStore, @unchecked Sendable {
    struct Locked: Error {}
    var keys: [String: String] = [:]
    var locked = false
    func hasKey(named name: String) throws -> Bool { keys[name] != nil }
    func key(named name: String) throws -> String? { if locked { throw Locked() } else { keys[name] } }
    func save(_ key: String?, named name: String) throws { if locked { throw Locked() } else { keys[name] = key } }
}

nonisolated struct NoModel: LocalSpeechModel {
    let isInstalled = false
    let facts = SpeechModelFacts(id: "none", name: "None", maker: "", licence: "", size: 1, accuracy: 1, languages: "", goodFor: "")
    func download(_ progress: @escaping @Sendable (Double) -> Void) async throws {}
    func delete() throws {}
    func engine() async throws -> any SpeechEngine { throw SpeechProblem.noModel }
}

nonisolated struct FakeTranscriber: Transcriber {
    var result: Result<[Speech], SpeechProblem> = .success([Speech(start: 0, end: 1, text: "Hello", speaker: .me)])
    func transcribe(_ recording: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [Speech] { try result.get() }
}

@MainActor func testDefaults() throws -> UserDefaults { try #require(UserDefaults(suiteName: "noter-recording-\(UUID().uuidString)")) }

nonisolated func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "noter-recording-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

@Suite(.serialized) struct RecordingTests {
    // MARK: States

    private func withRecorder(_ work: (Recorder, FakeCapture, URL) async throws -> Void) async throws {
        let (folder, capture) = (try temporaryFolder(), FakeCapture())
        defer { try? FileManager.default.removeItem(at: folder) }
        try await work(Recorder(capture: capture, defaults: try testDefaults()), capture, folder)
    }

    @Test func recordingGoesThroughItsStates() async throws {
        try await withRecorder { recorder, capture, folder in
            #expect(await recorder.stop() == nil)
            await recorder.pause()
            #expect(recorder.state == .idle && capture.calls.isEmpty)
            #expect(await recorder.start(for: "a.md", in: folder))
            #expect(recorder.state == .recording && capture.sources?.mac == Recorder.canRecordMacAudio)
            #expect(await !recorder.start(for: "b.md", in: folder))
            await recorder.pause()
            #expect(recorder.state == .paused)
            await recorder.resume()
            recorder.noteMoved(from: "a.md", to: "c.md")
            #expect(recorder.state == .recording && RecordingDraft.left(in: folder).first?.note == "c.md")
            let draft = try #require(await recorder.stop())
            #expect(draft.note == "c.md" && FileManager.default.fileExists(atPath: draft.audio.path(percentEncoded: false)))
            #expect(recorder.state == .idle && capture.calls == ["start", "pause", "resume", "stop"])
        }
    }

    @Test func aRecordingThatCannotStartLeavesNothing() async throws {
        try await withRecorder { recorder, capture, folder in
            capture.allowed = false
            #expect(await !recorder.start(for: nil, in: folder))
            #expect(recorder.notice == .microphoneDenied && capture.calls.isEmpty)
            (capture.allowed, capture.startError) = (true, CocoaError(.fileWriteOutOfSpace))
            #expect(await !recorder.start(for: nil, in: folder))
            guard case .failed = recorder.notice else {
                Issue.record("\(String(describing: recorder.notice))")
                return
            }
            #expect(recorder.state == .idle && RecordingDraft.left(in: folder).isEmpty)
        }
    }

    @Test func theUserHearsAboutProblemsWhileTheyLast() async throws {
        try await withRecorder { recorder, capture, folder in
            capture.macProblem = "broken"
            capture.next = AudioMeter(seconds: 1, microphone: 0.1)
            #expect(await recorder.start(for: nil, in: folder))
            #expect(recorder.notice == .macFailed("broken") && recorder.seconds == 1 && recorder.levels.last == 0.1)
            capture.next.microphoneLost = true
            recorder.tick()
            #expect(recorder.notice == .microphoneLost)
            capture.next.microphoneLost = false
            recorder.tick()
            #expect(recorder.notice == .macFailed("broken"))
            capture.next.failure = "disk"
            _ = await recorder.stop()
            #expect(recorder.notice == .failed("disk"))
        }
    }

    // MARK: Silence

    @Test func onlySilenceFromTheBeginningIsAProblem() {
        var watch = SilenceWatch(floor: 0.001, patience: 8)
        let answers = [(0, 7.9), (0.001, 8), (0.01, 9), (0, 600)].map { watch.isSilent(Float($0.0), after: $0.1) }
        #expect(answers == [false, true, false, false])
    }

    @Test func aMacThatGivesOnlyZerosIsReported() async throws {
        try await withRecorder { recorder, capture, folder in
            capture.next = AudioMeter(seconds: 14, microphone: 0.1, mac: 0)
            #expect(await recorder.start(for: nil, in: folder))
            #expect(recorder.notice == nil)
            capture.next.seconds = 15
            recorder.tick()
            #expect(recorder.notice == .macSilent)
            capture.next.mac = 0.2
            recorder.tick()
            #expect(recorder.notice == nil)
            _ = await recorder.stop()
        }
        try await withRecorder { recorder, capture, folder in
            capture.next = AudioMeter(seconds: 9)
            #expect(await recorder.start(for: nil, in: folder))
            #expect(recorder.notice == .microphoneSilent)
            _ = await recorder.stop()
        }
    }

    // MARK: Sound

    @Test func aSideWithoutSoundIsFilledWithSilence() {
        var track = RecordingTrack()
        track.add([Float](repeating: 1, count: 100))
        let early = track.take(50)
        #expect(early == [Float](repeating: 0, count: 50))
        track.add([Float](repeating: 1, count: RecordingTrack.cushion))
        let sound = track.take(50)
        #expect(sound == [Float](repeating: 1, count: 50))
        let rest = track.take(track.rest + 10)
        #expect(rest.last == 0 && rest.count { $0 == 1 } == RecordingTrack.cushion + 50)
        // A device that runs ahead is brought back.
        track.add([Float](repeating: 1, count: 100_000))
        let late = track.take(100)
        #expect(late.count == 100 && track.rest == RecordingTrack.cushion)
    }

    @Test func samplesComeOutInOrderAndAsOneChannel() {
        let queue = SampleQueue()
        func add(_ left: [Float], _ right: [Float], rate: Double = 48_000) {
            var both = zip(left, right).flatMap { [$0, $1] }
            both.withUnsafeMutableBytes { bytes in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
                queue.add(UnsafeMutableAudioBufferListPointer(&list), rate: rate)
            }
        }
        add([1, 2], [3, 4])
        add([5], [5])
        var (samples, rate) = queue.take()
        #expect(samples == [2, 3, 5] && rate == 48_000)
        #expect(queue.take().samples.isEmpty)
        // Around the end of the memory.
        let many = (0..<300_000).map(Float.init)
        for _ in 0..<3 {
            add(many, many)
            #expect(queue.take().samples == many)
        }
        add([1], [1])
        add([2], [2], rate: 44_100)
        (samples, rate) = queue.take()
        #expect(samples == [2] && rate == 44_100)
    }

    @Test func aRecordingCutOffInTheMiddleOfAPacketIsReadable() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (whole, torn, result) = (folder.appending(path: "a.aac"), folder.appending(path: "b.aac"), folder.appending(path: "b.m4a"))
        try writeTone(to: whole, seconds: 10, channels: [[1...2], [5...6]])
        let data = try Data(contentsOf: whole)
        try data.prefix(data.count - 37).write(to: torn)
        try RecordingFile.finish(torn, into: result)
        let file = try AVAudioFile(forReading: result)
        #expect(abs(Double(file.length) / file.processingFormat.sampleRate - 10) < 0.3 && file.processingFormat.channelCount == 2)
        // Each side keeps its own sound.
        let pieces = try RecordingReader(result).pieces()
        #expect(pieces.map(\.channel) == [0, 1])
        #expect(pieces.count == 2 && abs(pieces[0].start - 0.75) < 0.2 && abs(pieces[1].start - 4.75) < 0.2)
        #expect(throws: (any Error).self) { try RecordingFile.finish(folder.appending(path: "none.aac"), into: result) }
    }

    /// Without these the system never asks, and the Mac gives silence.
    @Test func theAppSaysWhyItRecords() {
        for key in ["NSMicrophoneUsageDescription", "NSAudioCaptureUsageDescription"] { #expect(Bundle.main.object(forInfoDictionaryKey: key) is String, "\(key)") }
    }

    // MARK: Notes

    private func withVault(_ files: [String: String], services: Transcription.Services? = nil, _ work: (AppModel, URL, FakeCapture) async throws -> Void) async throws {
        let folder = try temporaryFolder()
        for (name, text) in files { try text.write(to: folder.appending(path: name), atomically: true, encoding: .utf8) }
        let saved = UserDefaults.standard.string(forKey: Preference.vault)
        let data = try AppModel.dataFolder(for: folder)
        defer {
            UserDefaults.standard.set(saved, forKey: Preference.vault)
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(atPath: data)
        }
        let (capture, defaults) = (FakeCapture(), try testDefaults())
        let recorder = Recorder(capture: capture, defaults: defaults)
        recorder.remind()
        let model = AppModel(recorder: recorder, speech: SpeechSettings(keys: FakeKeys(), models: [NoModel()], defaults: defaults),
                             services: services ?? Transcription.Services(transcriber: { FakeTranscriber() }, summariser: { nil }))
        await model.open(folder)
        try await work(model, folder, capture)
    }

    private func text(_ folder: URL, _ path: String) throws -> String { try String(contentsOf: folder.appending(path: path), encoding: .utf8) }
    private func attachments(_ folder: URL) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "attachments").path(percentEncoded: false))) ?? [] }

    @Test func aRecordingAndItsTranscriptEndUpInTheNote() async throws {
        try await withVault(["a.md": "Before\n"]) { model, folder, _ in
            await model.show("a.md")
            await model.record(in: "a.md")
            // Typed during the meeting.
            model.edited("Before\n\nTyped\n")
            await model.finishRecording()
            await model.transcription.finish()
            let (note, files) = (try text(folder, "a.md"), attachments(folder))
            #expect(files.count == 1 && note.hasPrefix("Before\n\nTyped\n\n## "))
            let name = try #require(files.first)
            #expect(note.contains("![[\(name)]]\n\n### \(tr("Transcript"))\n\n**0:00 · \(tr("Me"))** Hello\n"))
            #expect(model.document?.body == note && model.recordingsToTranscribe.isEmpty)
            #expect(try AVAudioFile(forReading: folder.appending(path: "attachments/\(files[0])")).length > 0)
            let drafts = URL(filePath: try AppModel.dataFolder(for: folder)).appending(path: "recordings")
            #expect(try FileManager.default.contentsOfDirectory(atPath: drafts.path(percentEncoded: false)).isEmpty)
        }
    }

    @Test func withoutANoteAMeetingGetsItsOwn() async throws {
        try await withVault([:]) { model, folder, _ in
            await model.record()
            let path = try #require(model.document?.path)
            #expect(path.hasPrefix(tr("Meetings") + "/"))
            await model.move(path, to: tr("Meetings"), title: "Renamed")
            await model.finishRecording(transcribing: false)
            #expect(try text(folder, "\(tr("Meetings"))/Renamed.md").contains("![["))
            #expect(model.recordingsToTranscribe.count == 1)
        }
    }

    @Test func withoutAMicrophoneThereIsNoEmptyNote() async throws {
        try await withVault([:]) { model, _, capture in
            capture.allowed = false
            await model.record()
            #expect(model.allNotes.isEmpty && model.recorder.notice == .microphoneDenied)
        }
    }

    @Test func theReminderComesFirstAndOnce() async throws {
        let (capture, defaults) = (FakeCapture(), try testDefaults())
        let recorder = Recorder(capture: capture, defaults: defaults)
        #expect(!recorder.reminded)
        recorder.remind()
        #expect(Recorder(capture: capture, defaults: defaults).reminded)
    }

    @Test func theChosenDevicesAreRecorded() async throws {
        let (folder, capture, defaults) = (try temporaryFolder(), FakeCapture(), try testDefaults())
        defer { try? FileManager.default.removeItem(at: folder) }
        let recorder = Recorder(capture: capture, defaults: defaults)
        #expect(recorder.input == nil && recorder.output == nil)
        recorder.use(input: "desk-mic")
        recorder.use(output: "headphones")
        let next = Recorder(capture: capture, defaults: defaults)
        #expect(await next.start(for: "a.md", in: folder))
        #expect(capture.sources == AudioSources(mac: Recorder.canRecordMacAudio, input: "desk-mic", output: "headphones"))
        _ = await next.stop()
        next.use(input: nil)
        #expect(Recorder(capture: capture, defaults: defaults).input == nil)
        #expect(AudioDevice.object("no such device") == nil && AudioDevice.all(.output).allSatisfy { AudioDevice.object($0.id) != nil })
    }

    @Test func aDeletedNoteDoesNotTakeTheRecordingWithIt() async throws {
        try await withVault(["a.md": "A\n"]) { model, folder, _ in
            await model.record(in: "a.md")
            try FileManager.default.removeItem(at: folder.appending(path: "a.md"))
            await model.finishRecording(transcribing: false)
            let note = try #require(model.allNotes.first { $0.path.hasPrefix(tr("Meetings") + "/") })
            #expect(try text(folder, note.path).contains("![[") && attachments(folder).count == 1)
        }
    }

    @Test func aCrashedRecordingComesBackWhenTheFolderIsOpened() async throws {
        try await withVault(["a.md": "A\n"]) { model, folder, _ in
            let drafts = URL(filePath: try AppModel.dataFolder(for: folder)).appending(path: "recordings")
            let draft = try RecordingDraft.create(note: "a.md", in: drafts)
            try writeTone(to: draft.audio, seconds: 2, channels: [[0...1]])
            // Another copy of Noter still records.
            var lock = draft.lock()
            #expect(lock != nil && draft.lock() == nil)
            await model.recoverRecordings()
            #expect(attachments(folder).isEmpty)
            lock = nil
            await model.recoverRecordings()
            #expect(try text(folder, "a.md").contains("![[\(draft.name)]]") && attachments(folder) == [draft.name])
            #expect(RecordingDraft.left(in: drafts).isEmpty && model.message != nil)
            // Without its details the sound still gets a note.
            let lost = try RecordingDraft.create(note: nil, in: drafts, now: .now + 5)
            try writeTone(to: lost.audio, seconds: 2, channels: [[0...1]])
            try Data("{".utf8).write(to: drafts.appending(path: lost.name.replacing(".m4a", with: ".json")))
            await model.recoverRecordings()
            #expect(attachments(folder).count == 2)
        }
    }

    @Test func aFailedTranscriptionKeepsTheRecordingAndCanBeTriedAgain() async throws {
        var answers: [Result<[Speech], SpeechProblem>] = [.failure(.unreachable(.openAI)), .success([Speech(start: 65, end: 70, text: "Later", speaker: .others)])]
        let services = Transcription.Services(transcriber: { FakeTranscriber(result: answers.removeFirst()) }, summariser: { nil })
        try await withVault(["a.md": "A\n"], services: services) { model, folder, _ in
            await model.show("a.md")
            await model.record(in: "a.md")
            await model.finishRecording()
            await model.transcription.finish()
            guard case .failed(_, inSettings: false) = model.transcription.state else {
                Issue.record("\(model.transcription.state)")
                return
            }
            #expect(attachments(folder).count == 1 && model.recordingsToTranscribe.count == 1)
            model.transcription.tryAgain()
            await model.transcription.finish()
            #expect(model.transcription.state == .idle)
            let (note, line) = (try text(folder, "a.md"), "**1:05 · \(tr("Others"))** Later")
            #expect(note.contains(line))
        }
    }
}

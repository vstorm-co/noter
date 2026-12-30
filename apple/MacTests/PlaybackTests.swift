import AVFoundation
import Testing
@testable import Noter

@Suite struct PlaybackTests {
    /// Three seconds of a call: the user speaks in the first one, the others in the last one.
    private func recording() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).m4a")
        try writeTone(to: url, seconds: 3, channels: [[0.2...0.8], [2.2...2.8]])
        return url
    }

    private func defaults() throws -> UserDefaults { try #require(UserDefaults(suiteName: "playback-\(UUID().uuidString)")) }

    private struct Ears { let left: Float, right: Float }

    /// What reaches each ear. The sound is computed, so no device is needed and nothing is heard.
    private func listen(_ engine: AVAudioEngine, seconds: Double) throws -> Ears {
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4_096))
        var (left, right, rest) = (Float(0), Float(0), Int(seconds * engine.manualRenderingFormat.sampleRate))
        while rest > 0 {
            #expect(try engine.renderOffline(AVAudioFrameCount(min(rest, 4_096)), to: buffer) == .success)
            let data = try #require(buffer.floatChannelData)
            for frame in 0..<Int(buffer.frameLength) { (left, right) = (max(left, abs(data[0][frame])), max(right, abs(data[1][frame]))) }
            rest -= Int(buffer.frameLength)
        }
        return Ears(left: left, right: right)
    }

    private func engine() throws -> AVAudioEngine {
        let engine = AVAudioEngine()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4_096)
        return engine
    }

    @Test func bothSidesOfACallAreHeardInBothEars() throws {
        let engine = try engine()
        let playback = Playback(engine: engine, defaults: try defaults())
        try playback.play("a.m4a", at: try recording())
        #expect(playback.isPlaying && abs(playback.duration - 3) < 0.1)
        let me = try listen(engine, seconds: 1)
        #expect(me.left > 0.1 && abs(me.left - me.right) < 0.01)
        try playback.seek(to: 2)
        let others = try listen(engine, seconds: 0.9)
        #expect(others.left > 0.1 && abs(others.left - others.right) < 0.01)
    }

    @Test func aPlaceIsKeptAndTheEndStartsAgain() throws {
        let engine = try engine()
        let playback = Playback(engine: engine, defaults: try defaults())
        try playback.play("a.m4a", at: try recording(), from: 1)
        _ = try listen(engine, seconds: 1)
        playback.pause()
        #expect(!playback.isPlaying && (1.7...2.1).contains(playback.time))
        try playback.seek(to: 99)
        #expect(playback.time == playback.duration && !playback.isPlaying)
        try playback.toggle()
        #expect(playback.isPlaying && playback.time == 0)
        playback.close()
        #expect(playback.recording == nil && !playback.isPlaying)
    }

    @Test func fasterSpeechCoversMore() throws {
        let (engine, defaults) = (try engine(), try defaults())
        let playback = Playback(engine: engine, defaults: defaults)
        playback.rate = 2
        try playback.play("a.m4a", at: try recording())
        _ = try listen(engine, seconds: 1)
        playback.update()
        #expect(playback.time > 1.6)
        #expect(Playback(engine: try self.engine(), defaults: defaults).rate == 2)
    }

    @Test func aFileThatIsNotSoundSaysSo() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).m4a")
        try Data("not sound".utf8).write(to: url)
        let playback = Playback(engine: try engine(), defaults: try defaults())
        #expect(throws: (any Error).self) { try playback.play("a.m4a", at: url) }
        #expect(playback.recording == nil && !playback.isPlaying)
    }

    // MARK: Times in a note

    private let note = "**0:01** not a recording\n\n![[Recording A.m4a]]\n\n**0:04 · Me** Hello\n\n**1:00:07 · Others** Hi\n\n![[Recording B.m4a]]\n\n**0:02** Other\n"

    private func editor(_ text: String) -> EditorCoordinator {
        let editor = EditorCoordinator()
        editor.show(text, of: Document(path: "a.md", text: text))
        return editor
    }

    @Test func aTimeLeadsIntoTheRecordingAboveIt() {
        let (editor, text) = (editor(note), note as NSString)
        func target(_ part: String) -> LinkTarget? { editor.engine.target(at: text.range(of: part).location) }
        #expect(target("0:01") == nil)
        #expect(target("0:04")?.name == "Recording A.m4a" && target("0:04")?.moment == 4)
        #expect(target("1:00:07")?.name == "Recording A.m4a" && target("1:00:07")?.moment == 3607)
        #expect(target("0:02")?.name == "Recording B.m4a" && target("0:02")?.moment == 2)
        #expect(target("Hello") == nil)
        let plain = self.editor("**10:00** Lunch\n")
        #expect(plain.engine.storage.attribute(.target, at: 3, effectiveRange: nil) == nil)
    }

    @Test func whatIsHeardIsMarked() {
        let (editor, text) = (editor(note), note as NSString)
        func spoken(_ time: TimeInterval, _ recording: String? = "Recording A.m4a") -> String? {
            editor.engine.follow(recording, at: time)
            return editor.engine.layout.spoken.map { text.substring(with: $0).trimmingCharacters(in: .newlines) }
        }
        #expect(spoken(1) == nil)
        #expect(spoken(5) == "**0:04 · Me** Hello")
        #expect(spoken(4_000) == "**1:00:07 · Others** Hi")
        #expect(spoken(9, "Recording B.m4a") == "**0:02** Other")
        #expect(spoken(9, nil) == nil)
    }
}

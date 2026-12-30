import Foundation
import os
import Testing
@testable import Noter

/// Answers requests without the network.
nonisolated private final class Stub: URLProtocol, @unchecked Sendable {
    struct Answer { var status = 200; var body = "{}"; var headers: [String: String] = [:]; var error: URLError.Code? }
    struct Sent { let request: URLRequest; let body: Data }
    static let state = OSAllocatedUnfairLock(initialState: (answers: [Answer](), sent: [Sent]()))

    static func prepare(_ answers: [Answer]) -> URLSession {
        state.withLock { $0 = (answers, []) }
        let settings = URLSessionConfiguration.ephemeral
        settings.protocolClasses = [Stub.self]
        return URLSession(configuration: settings)
    }
    static var sent: [Sent] { state.withLockUnchecked { $0.sent } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var part = [UInt8](repeating: 0, count: 65_536)
            while case let count = stream.read(&part, maxLength: part.count), count > 0 { body += part.prefix(count) }
            stream.close()
        }
        let sent = Sent(request: request, body: body)
        // The last answer stays for further requests.
        let answer = Self.state.withLockUnchecked { state in
            state.sent.append(sent)
            return state.answers.count > 1 ? state.answers.removeFirst() : state.answers[0]
        }
        if let code = answer.error { client?.urlProtocol(self, didFailWithError: URLError(code)); return }
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil, headerFields: answer.headers) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

nonisolated private final class Waits: Sendable {
    private let all = OSAllocatedUnfairLock(initialState: [Duration]())
    var list: [Duration] { all.withLock { $0 } }
    func add(_ duration: Duration) { all.withLock { $0.append(duration) } }
}

nonisolated private struct FakeEngine: SpeechEngine {
    var width = 2
    let answer: @Sendable ([Float]) async throws -> String
    func text(of samples: [Float]) async throws -> String { try await answer(samples) }
}

@Suite(.serialized) struct TranscriptionTests {
    // MARK: Markdown

    private let name = "Recording 2026-12-30 10.00.00.m4a"

    @Test func timesAreShort() {
        #expect([0, 59.9, 65, 3_725, -1].map(\.clock) == ["0:00", "0:59", "1:05", "1:02:05", "0:00"])
    }

    @Test func wordsOfAServiceCannotChangeTheNote() {
        let speeches = [Speech(start: 1, end: 2, text: "# Title\n- [ ] task", speaker: .person(2)), Speech(start: 3, end: 4, text: "Hi", speaker: nil)]
        #expect(RecordingText.markdown(speeches) == "**0:01 · \(tr("Speaker \(2)"))** # Title - [ ] task\n\n**0:03** Hi")
    }

    @Test func aTranscriptGoesUnderItsRecording() {
        let other = "Nagranie 2026-12-29 09.00.00.m4a"
        let note = "# A\n\n![[\(name)]]\n\nText\n\n![[\(other)]]\n"
        #expect(RecordingText.withoutTranscript(in: note) == [name, other])
        let result = RecordingText.adding(transcript: [Speech(start: 0, end: 1, text: "Hi", speaker: .me)], of: name, to: note)
        #expect(result == "# A\n\n![[\(name)]]\n\n### \(tr("Transcript"))\n\n**0:00 · \(tr("Me"))** Hi\n\nText\n\n![[\(other)]]\n")
        #expect(RecordingText.withoutTranscript(in: result) == [other])
        // The link was deleted in the meantime.
        #expect(RecordingText.adding(transcript: [Speech(start: 0, end: 1, text: "Hi", speaker: nil)], of: name, to: "A\n").hasPrefix("A\n\n![[\(name)]]\n\n###"))
        // Any other sound file is left alone.
        #expect(RecordingText.withoutTranscript(in: "![[song.m4a]]").isEmpty)
    }

    @Test func nextStepsBecomeTasksUnderTheirHeading() {
        let summary = MeetingSummary(text: "Agreed.", nextSteps: ["Send\nthe offer", "  "])
        let empty = "## Notes\n\n## Next steps\n\n- [ ] \n\n![[\(name)]]\n"
        #expect(RecordingText.adding(summary: summary, of: name, to: empty) == "## Notes\n\n## Next steps\n\n- [ ] Send the offer\n\n![[\(name)]]\n\n### \(tr("Summary"))\n\nAgreed.\n")
        let polish = "## Następne kroki\n\n- [ ] Raz\n\n## Inne\n![[\(name)]]\n"
        #expect(RecordingText.adding(summary: summary, of: name, to: polish).hasPrefix("## Następne kroki\n\n- [ ] Raz\n- [ ] Send the offer\n\n## Inne\n"))
        #expect(RecordingText.adding(summary: summary, of: name, to: "![[\(name)]]\n").hasSuffix("## \(tr("Next steps"))\n\n- [ ] Send the offer\n"))
        #expect(RecordingText.adding(summary: MeetingSummary(text: "", nextSteps: []), of: name, to: empty) == empty)
    }

    // MARK: Pieces

    private func levels(_ parts: [(Double, Float)]) -> [Float] { parts.flatMap { [Float](repeating: $1, count: Int(($0 / SpeechPieces.step).rounded())) } }

    @Test func piecesFollowThePausesOfSpeech() {
        #expect(SpeechPieces.find(in: levels([(20, 0)]), channel: 0).isEmpty)
        #expect(SpeechPieces.find(in: [], channel: 0).isEmpty)
        let two = SpeechPieces.find(in: levels([(2, 0.0001), (3, 0.1), (0.5, 0.0001), (2, 0.1), (3, 0.0001), (1, 0.1)]), channel: 1)
        #expect(two.count == 2 && two.allSatisfy { $0.channel == 1 })
        #expect(abs(two[0].start - 1.75) < 0.01 && abs(two[0].end - 7.75) < 0.01 && abs(two[1].end - 11.5) < 0.01)
        // Somebody who never stops is cut at the quietest moment, without a hole.
        let long = SpeechPieces.find(in: levels([(27, 0.1), (0.1, 0.03), (40, 0.1)]), channel: 0)
        #expect(long.count >= 2 && long.allSatisfy { $0.end - $0.start <= 31 } && abs(long[0].end - 27) < 0.11)
        #expect(zip(long, long.dropFirst()).allSatisfy { $0.end == $1.start })
    }

    private func recording(_ channels: [[ClosedRange<Double>]], seconds: Double = 8) throws -> URL {
        let folder = try temporaryFolder()
        let (raw, file) = (folder.appending(path: "a.aac"), folder.appending(path: "a.m4a"))
        try writeTone(to: raw, seconds: seconds, channels: channels)
        try RecordingFile.finish(raw, into: file)
        return file
    }

    @Test func eachSideOfACallIsSomebodyElse() async throws {
        let file = try recording([[1...2, 5...6], [3...3.5]])
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let speeches = try await PieceTranscriber(engine: FakeEngine { "\(Int((Double($0.count) / 1600).rounded()))" }).transcribe(file) { _ in }
        #expect(speeches.map(\.speaker) == [.me, .others, .me])
        // In tenths of a second: what was said and a margin on both sides, at the rate the models expect.
        #expect(speeches.allSatisfy { (9...17).contains(Int($0.text) ?? 0) } && abs(speeches[1].start - 2.75) < 0.2, "\(speeches)")
        await #expect(throws: SpeechProblem.noSpeech) { try await PieceTranscriber(engine: FakeEngine { _ in " " }).transcribe(file) { _ in } }
        await #expect(throws: SpeechProblem.unreadable) { try await PieceTranscriber(engine: FakeEngine { _ in "a" }).transcribe(file.deletingLastPathComponent().appending(path: "none.m4a")) { _ in } }
        let silent = try recording([[]])
        defer { try? FileManager.default.removeItem(at: silent.deletingLastPathComponent()) }
        await #expect(throws: SpeechProblem.noSpeech) { try await PieceTranscriber(engine: FakeEngine { _ in "a" }).transcribe(silent) { _ in } }
    }

    // MARK: Services

    private func openAI(_ answers: [Stub.Answer], waits: Waits = Waits()) -> OpenAISpeech {
        OpenAISpeech(key: "sk-test", requests: SpeechRequests(service: .openAI, session: Stub.prepare(answers), wait: { waits.add($0) }))
    }

    @Test func openAIGetsAPieceAsAWaveFile() async throws {
        let text = try await openAI([.init(body: #"{"text":"Hello"}"#)]).text(of: [0, 1, -1])
        let sent = try #require(Stub.sent.first)
        #expect(text == "Hello" && sent.request.url?.absoluteString == "https://api.openai.com/v1/audio/transcriptions" && sent.request.httpMethod == "POST")
        #expect(sent.request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        let body = String(decoding: sent.body, as: UTF8.self)
        #expect(body.contains("name=\"model\"\r\n\r\ngpt-transcribe\r\n") && body.contains("filename=\"piece.wav\""))
        #expect(sent.body.range(of: OpenAISpeech.wave([0, 1, -1])) != nil && OpenAISpeech.wave([0, 1, -1]).count == 50)
    }

    @Test func errorsHaveAMeaningAndNeverRepeatTheAnswer() async throws {
        let cases: [(Stub.Answer, SpeechProblem)] = [
            (.init(status: 401, body: #"{"error":{"code":"invalid_api_key","message":"Incorrect API key: sk-te***"}}"#), .refusedKey(.openAI)),
            (.init(status: 429, body: #"{"error":{"code":"insufficient_quota"}}"#), .noCredit(.openAI)),
            (.init(status: 413), .tooLarge(.openAI)),
            (.init(status: 400, body: #"{"error":{"code":"Your key sk-te is wrong"}}"#), .refused(.openAI, status: 400, code: nil)),
            (.init(status: 400, body: #"{"error":{"code":"invalid_value"}}"#), .refused(.openAI, status: 400, code: "invalid_value")),
            (.init(body: "<html>"), .badAnswer(.openAI)),
            (.init(error: .notConnectedToInternet), .unreachable(.openAI)),
        ]
        for (answer, problem) in cases {
            await #expect(throws: problem) { try await openAI([answer]).text(of: [0]) }
            #expect(Stub.sent.count == 1, "\(problem)")
        }
    }

    @Test func aBusyServiceIsAskedAgainAFewTimes() async throws {
        let waits = Waits()
        let text = try await openAI([.init(status: 429, headers: ["Retry-After": "7"]), .init(status: 503), .init(error: .networkConnectionLost), .init(body: #"{"text":"A"}"#)], waits: waits).text(of: [0])
        #expect(text == "A" && waits.list == [.seconds(7), .seconds(4), .seconds(8)])
        await #expect(throws: SpeechProblem.busy(.openAI)) { try await openAI([.init(status: 500)]).text(of: [0]) }
        #expect(Stub.sent.count == 4)
        await #expect(throws: SpeechProblem.busy(.openAI)) { try await openAI([.init(status: 429, headers: ["Retry-After": "3600"])]).text(of: [0]) }
        #expect(Stub.sent.count == 1)
    }

    private func elevenLabs(_ answers: [Stub.Answer]) -> ElevenLabsSpeech {
        ElevenLabsSpeech(key: "xi-test", requests: SpeechRequests(service: .elevenLabs, session: Stub.prepare(answers), wait: { _ in }))
    }

    @Test func elevenLabsGetsTheWholeRecording() async throws {
        let call = try recording([[1...2], [3...4]])
        defer { try? FileManager.default.removeItem(at: call.deletingLastPathComponent()) }
        let words = #"{"words":[{"text":"Hi","type":"word","start":3,"end":3.4,"channel_index":1},{"text":"Hello","type":"word","start":1,"end":1.4,"channel_index":0},{"text":" ","type":"spacing","channel_index":0},{"text":"you","type":"word","start":1.5,"end":1.9,"channel_index":0}]}"#
        let speeches = try await elevenLabs([.init(body: words)]).transcribe(call) { _ in }
        #expect(speeches == [Speech(start: 1, end: 1.9, text: "Hello you", speaker: .me), Speech(start: 3, end: 3.4, text: "Hi", speaker: .others)])
        let sent = try #require(Stub.sent.first)
        let body = String(decoding: sent.body, as: UTF8.self)
        #expect(sent.request.value(forHTTPHeaderField: "xi-api-key") == "xi-test")
        let sound = try Data(contentsOf: call)
        #expect(sent.body.range(of: sound) != nil)
        #expect(body.contains("name=\"use_multi_channel\"\r\n\r\ntrue") && body.contains("name=\"diarize\"\r\n\r\nfalse") && body.contains("scribe_v3"))

        let room = try recording([[1...2]])
        defer { try? FileManager.default.removeItem(at: room.deletingLastPathComponent()) }
        let voices = #"{"words":[{"text":"A","type":"word","start":1,"end":1.2,"speaker_id":"speaker_4"},{"text":"B","type":"word","start":1.3,"end":1.5,"speaker_id":"speaker_0"}]}"#
        #expect(try await elevenLabs([.init(body: voices)]).transcribe(room) { _ in }.map(\.speaker) == [.person(1), .person(2)])
        let single = try #require(Stub.sent.first)
        #expect(!String(decoding: single.body, as: UTF8.self).contains("use_multi_channel"))
        // The whole file may have been charged for already.
        await #expect(throws: SpeechProblem.unreachable(.elevenLabs)) { try await elevenLabs([.init(error: .networkConnectionLost)]).transcribe(room) { _ in } }
        #expect(Stub.sent.count == 1)
        await #expect(throws: SpeechProblem.noCredit(.elevenLabs)) { try await elevenLabs([.init(status: 401, body: #"{"detail":{"status":"quota_exceeded"}}"#)]).transcribe(room) { _ in } }
        await #expect(throws: SpeechProblem.noSpeech) { try await elevenLabs([.init(body: #"{"words":[]}"#)]).transcribe(room) { _ in } }
    }

    @Test func aSummaryIsReadOnlyWhenItIsComplete() async throws {
        func summary(_ body: String) -> SummaryWriter { SummaryWriter(model: OpenAILanguage(key: "sk-test", requests: SpeechRequests(service: .openAI, session: Stub.prepare([.init(body: body)])))) }
        let speeches = [Speech(start: 0, end: 1, text: "Hello", speaker: .me)]
        let done = #"{"status":"completed","output":[{"type":"reasoning"},{"type":"message","content":[{"type":"output_text","text":"{\"summary\":\"S\",\"next_steps\":[\"N\"]}"}]}]}"#
        #expect(try await summary(done)(speeches) == MeetingSummary(text: "S", nextSteps: ["N"]))
        let sent = try #require(Stub.sent.first)
        let body = try #require(try JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
        #expect(body["store"] as? Bool == false && (body["input"] as? String)?.contains("Hello") == true)
        await #expect(throws: SpeechProblem.badAnswer(.openAI)) { try await summary(done.replacing("completed", with: "incomplete"))(speeches) }
    }

    // MARK: Work

    private func job(_ name: String) -> Transcription.Job { Transcription.Job(recording: name, audio: URL(filePath: "/none"), note: "a.md") }

    @Test func aFailedSummaryDoesNotPayForTheTranscriptAgain() async {
        var (transcripts, summaries) = (0, 0)
        let services = Transcription.Services(transcriber: { transcripts += 1; return FakeTranscriber() }, summariser: {
            summaries += 1
            if summaries == 1 { throw SpeechProblem.noKey(.openAI) }
            return { _ in MeetingSummary(text: "S", nextSteps: []) }
        })
        let transcription = Transcription(services: services)
        var note = "![[\(name)]]\n"
        transcription.change = { _, edit in note = edit(note); return true }
        transcription.add(job(name))
        await transcription.finish()
        #expect(transcription.state == .failed(SpeechProblem.noKey(.openAI).localizedDescription, inSettings: true) && note.contains("Hello"))
        transcription.tryAgain()
        await transcription.finish()
        #expect(transcription.state == .idle && transcripts == 1 && note.contains("### \(tr("Summary"))\n\nS\n"))
    }

    @Test func cancellingLeavesTheNoteAloneAndGoesOn() async throws {
        nonisolated struct Endless: Transcriber {
            func transcribe(_ recording: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [Speech] {
                try await Task.sleep(for: .seconds(60))
                return []
            }
        }
        var first = true
        let transcription = Transcription(services: Transcription.Services(transcriber: { defer { first = false }; return first ? Endless() : FakeTranscriber() }, summariser: { nil }))
        var changed = 0
        transcription.change = { _, _ in changed += 1; return true }
        transcription.add(job("a"))
        transcription.add(job("b"))
        try await Task.sleep(for: .milliseconds(20))
        #expect(transcription.isBusy(with: "b") && transcription.job?.recording == "a")
        transcription.cancel()
        await transcription.finish()
        #expect(changed == 1 && transcription.state == .idle)
    }

    @Test func givingUpAFailedOneContinuesWithTheNext() async {
        var results: [Result<[Speech], SpeechProblem>] = [.failure(.unreadable), .success([Speech(start: 0, end: 1, text: "B", speaker: nil)])]
        let transcription = Transcription(services: Transcription.Services(transcriber: { FakeTranscriber(result: results.removeFirst()) }, summariser: { nil }))
        var changed = 0
        transcription.change = { _, _ in changed += 1; return true }
        transcription.add(job("a"))
        transcription.add(job("b"))
        await transcription.finish()
        #expect(changed == 0)
        transcription.dismiss()
        await transcription.finish()
        #expect(changed == 1 && transcription.state == .idle)
    }

    // MARK: Settings

    @Test func keysStayInTheirStore() async throws {
        let (keys, defaults) = (FakeKeys(), try testDefaults())
        let speech = SpeechSettings(keys: keys, model: NoModel(), defaults: defaults)
        #expect(speech.service == .local && !speech.summarises && speech.isAutomatic)
        await #expect(throws: SpeechProblem.noModel) { try await speech.transcriber() }
        speech.use(.openAI)
        await #expect(throws: SpeechProblem.noKey(.openAI)) { try await speech.transcriber() }
        speech.save(key: " sk-secret\n", for: .openAI)
        #expect(keys.keys == ["openAI": "sk-secret"] && speech.withKey == [.openAI])
        #expect(try await speech.transcriber() is PieceTranscriber)
        #expect(!defaults.dictionaryRepresentation().values.contains { "\($0)".contains("sk-secret") })
        let next = SpeechSettings(keys: keys, model: NoModel(), defaults: defaults)
        next.findKeys()
        #expect(next.service == .openAI && next.withKey == [.openAI])
        keys.locked = true
        next.save(key: nil, for: .openAI)
        #expect(next.keyProblem != nil && next.withKey == [.openAI])
        keys.locked = false
        next.save(key: nil, for: .openAI)
        #expect(keys.keys.isEmpty && next.withKey.isEmpty && next.keyProblem == nil)
    }

    @Test func theModelComesOnlyWhenAskedForAndCancellingRemovesIt() async throws {
        nonisolated final class Model: LocalSpeechModel, @unchecked Sendable {
            var (isInstalled, deleted, fails, endless) = (false, 0, false, false)
            let size: Int64 = 100
            func download(_ progress: @escaping @Sendable (Double) -> Void) async throws {
                progress(0.5)
                if endless { try await Task.sleep(for: .seconds(60)) }
                if fails { throw URLError(.networkConnectionLost) }
                isInstalled = true
            }
            func delete() throws { deleted += 1; isInstalled = false }
            func engine() async throws -> any SpeechEngine { throw SpeechProblem.noModel }
        }
        let model = Model()
        let download = ModelDownload(model: model)
        #expect(download.state == .missing)
        model.endless = true
        download.start()
        try await Task.sleep(for: .milliseconds(50))
        #expect(download.state == .downloading(0.5))
        download.cancel()
        await download.finish()
        #expect(download.state == .missing && model.deleted == 1)
        (model.endless, model.fails) = (false, true)
        download.start()
        await download.finish()
        guard case .failed = download.state else {
            Issue.record("\(download.state)")
            return
        }
        #expect(model.deleted == 1)
        model.fails = false
        download.start()
        await download.finish()
        #expect(download.state == .installed)
        download.delete()
        #expect(download.state == .missing)
    }

    @Test func theLocalModelNeverDownloadsByItself() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = ParakeetModel(folder: folder)
        #expect(!model.isInstalled)
        await #expect(throws: SpeechProblem.noModel) { try await model.engine() }
        try model.delete()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).isEmpty)
    }
}

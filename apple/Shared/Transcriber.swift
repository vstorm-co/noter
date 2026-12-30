import Foundation

/// Where speech becomes text.
nonisolated enum SpeechService: String, CaseIterable, Identifiable, Sendable {
    case local, openAI, elevenLabs

    var id: String { rawValue }
    var name: String {
        switch self {
        case .local: Self.localName
        case .openAI: "OpenAI"
        case .elevenLabs: "ElevenLabs"
        }
    }

    private static var localName: String {
        #if os(macOS)
        tr("On this Mac")
        #else
        tr("On this iPhone")
        #endif
    }
}

/// Why there is no transcript. The recording is never touched, so each of these can be tried again.
nonisolated enum SpeechProblem: LocalizedError, Equatable {
    case noModel
    case noKey(SpeechService)
    case refusedKey(SpeechService)
    case noCredit(SpeechService)
    /// Too many requests or a broken server, also after waiting.
    case busy(SpeechService)
    case tooLarge(SpeechService)
    case unreachable(SpeechService)
    /// `code` is a short word from the service. Its sentences are not shown, because they can repeat parts of a key.
    case refused(SpeechService, status: Int, code: String?)
    case badAnswer(SpeechService)
    case unreadable
    case noSpeech
    case noteNotChanged

    var errorDescription: String? {
        switch self {
        case .noModel: tr("Download the speech model first.")
        case .noKey(let service): tr("Add your \(service.name) key first.")
        case .refusedKey(let service): tr("\(service.name) did not accept the key.")
        case .noCredit(let service): tr("Your \(service.name) account has no credit left or has reached its limit.")
        case .busy(let service): tr("\(service.name) is busy. Try again in a few minutes.")
        case .tooLarge(let service): tr("The recording is too large for \(service.name).")
        case .unreachable(let service): tr("\(service.name) could not be reached.")
        case .refused(let service, let status, let code): tr("\(service.name) refused the request (\([String(status), code].compactMap(\.self).joined(separator: ", "))).")
        case .badAnswer(let service): tr("\(service.name) sent an answer Noter does not understand.")
        case .unreadable: tr("The recording could not be opened.")
        case .noSpeech: tr("No speech was found in the recording.")
        case .noteNotChanged: tr("The note could not be changed. The recording is safe.")
        }
    }

    /// The settings are the place to solve it.
    var isAboutSettings: Bool {
        switch self {
        case .noModel, .noKey, .refusedKey: true
        default: false
        }
    }
}

/// The only thing Noter knows about a service for transcription.
///
/// Reads a finished recording and returns speech in the order it began, or throws `SpeechProblem`. An empty recording is `noSpeech`,
/// never an empty result. Cancelling the task stops the work and throws `CancellationError`; a service may still charge for what it got.
nonisolated protocol Transcriber: Sendable {
    func transcribe(_ recording: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [Speech]
}

/// A model that turns one short piece of speech into text and knows nothing about time or people.
nonisolated protocol SpeechEngine: Sendable {
    /// How many pieces it takes at once.
    var width: Int { get }
    /// `samples` are one channel at `RecordingReader.rate`. Empty when nothing was said.
    func text(of samples: [Float]) async throws -> String
}

/// Gives a recording to an engine piece by piece. The time comes from the piece, and the speaker from its side of the recording.
nonisolated struct PieceTranscriber: Transcriber {
    let engine: any SpeechEngine

    func transcribe(_ recording: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [Speech] {
        let reader: RecordingReader
        do { reader = try RecordingReader(recording) } catch { throw SpeechProblem.unreadable }
        let (pieces, twoSides) = (try reader.pieces(), reader.channels == 2)
        var texts = [String](repeating: "", count: pieces.count)
        try await withThrowingTaskGroup(of: (Int, String).self) { group in
            var (next, done) = (0, 0)
            func add() throws {
                guard next < pieces.count else { return }
                let (index, samples) = (next, try reader.samples(of: pieces[next]))
                next += 1
                group.addTask { (index, try await engine.text(of: samples)) }
            }
            for _ in 0..<engine.width { try add() }
            while let (index, text) = try await group.next() {
                try Task.checkCancellation()
                texts[index] = text.trimmingCharacters(in: .whitespacesAndNewlines)
                done += 1
                progress(Double(done) / Double(pieces.count))
                try add()
            }
        }
        let speeches = zip(pieces, texts).filter { !$1.isEmpty }.map { piece, text in
            Speech(start: piece.start, end: piece.end, text: text, speaker: twoSides ? (piece.channel == 0 ? .me : .others) : nil)
        }
        guard !speeches.isEmpty else { throw SpeechProblem.noSpeech }
        return speeches
    }
}

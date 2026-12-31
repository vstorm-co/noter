import AISDKProvider
import AssemblyAIProvider
import AVFoundation
import DeepgramProvider
import Foundation
import GladiaProvider
import GoogleProvider
import GroqProvider
import MistralProvider
import XAIProvider

/// Services reached through the Swift AI SDK (https://github.com/teunlao/swift-ai-sdk). It knows how each one takes sound;
/// connections, repeated tries and errors stay with `SpeechRequests`.
nonisolated enum CloudSpeech {
    static func transcriber(_ service: AIService, key: String, session: URLSession = SpeechRequests.session) throws -> any Transcriber {
        let requests = SpeechRequests(service: service, session: session)
        guard let model = service.speechFacts?.model else { throw SpeechProblem.noModelChosen(service) }
        // A piece is short and cheap to send again. A whole recording may have been charged for already.
        let (piece, whole) = (requests.fetch(isCheap: true), requests.fetch(isCheap: false))
        func pieces(_ model: any TranscriptionModelV4) -> any Transcriber { PieceTranscriber(engine: PieceEngine(service: service, model: model)) }
        switch service {
        case .elevenLabs: return ElevenLabsSpeech(key: key, requests: requests)
        case .google: return pieces(createGoogle(settings: .init(apiKey: key, fetch: piece)).transcription(modelId: model))
        case .mistral: return pieces(createMistral(settings: .init(apiKey: key, fetch: piece)).transcription(.init(rawValue: model)))
        case .groq: return pieces(createGroq(settings: .init(apiKey: key, fetch: piece)).transcription(modelId: .init(rawValue: model)))
        case .xAI: return pieces(createXai(settings: .init(apiKey: key, fetch: piece)).transcription(modelId: .init(rawValue: model)))
        case .gladia: return pieces(createGladia(settings: .init(apiKey: key, fetch: piece)).transcription())
        case .deepgram: return WholeTranscriber(service: service, model: createDeepgram(settings: .init(apiKey: key, fetch: whole)).transcription(modelId: .init(rawValue: model)))
        case .assemblyAI: return WholeTranscriber(service: service, model: createAssemblyAI(settings: .init(apiKey: key, fetch: whole)).transcription(modelId: .init(rawValue: model)))
        default:
            guard let address = service.address else { throw SpeechProblem.noAddress }
            return PieceTranscriber(engine: OpenAISpeech(key: key, model: model, address: address, requests: requests))
        }
    }

    /// What the SDK says about an answer it could not read may repeat the answer, so the user gets words of Noter.
    static func generate(_ service: AIService, _ model: any TranscriptionModelV4, _ sound: Data, type: String, options: JSONObject? = nil) async throws -> TranscriptionModelV4Result {
        do {
            let name = service == .assemblyAI ? "assemblyai" : service.rawValue
            return try await model.doGenerate(options: .init(audio: .binary(sound), mediaType: type, providerOptions: options.map { [name: $0] }, abortSignal: { Task.isCancelled }))
        } catch let error as SpeechProblem { throw error } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            throw SpeechProblem.badAnswer(service)
        }
    }
}

nonisolated private struct PieceEngine: SpeechEngine {
    let service: AIService
    let model: any TranscriptionModelV4
    let width = 4

    func text(of samples: [Float]) async throws -> String { try await CloudSpeech.generate(service, model, OpenAISpeech.wave(samples), type: "audio/wav").text }
}

/// Services that hear a whole recording at once and tell voices apart.
nonisolated struct WholeTranscriber: Transcriber {
    let service: AIService
    let model: any TranscriptionModelV4

    func transcribe(_ recording: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [Speech] {
        let folder = FileManager.default.temporaryDirectory.appending(path: "noter-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let (sides, twoSides): ([(channel: Int, file: URL)], Bool)
        do {
            let reader = try RecordingReader(recording)
            // A silent side would cost as much as the other one, and some services call it an error.
            let spoken = Set(try reader.pieces().map(\.channel)).sorted()
            twoSides = reader.channels == 2
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            sides = try spoken.map { ($0, try reader.side($0, in: folder)) }
        } catch let error as CancellationError { throw error } catch { throw SpeechProblem.unreadable }
        let options = Self.options(service, tellsApart: !twoSides)
        let words = try await withThrowingTaskGroup(of: [SpokenWord].self) { group in
            for side in sides {
                group.addTask {
                    let answer = try await CloudSpeech.generate(service, model, try Data(contentsOf: side.file), type: "audio/mp4", options: options)
                    return Self.words(answer.response.body, of: service, channel: side.channel)
                }
            }
            return try await group.reduce(into: []) { $0 += $1 }
        }
        let speeches = SpokenWord.speeches(words, twoSides: twoSides)
        guard !speeches.isEmpty else { throw SpeechProblem.noSpeech }
        return speeches
    }

    private static func options(_ service: AIService, tellsApart: Bool) -> JSONObject {
        service == .deepgram
            ? ["smartFormat": .bool(true), "punctuate": .bool(true), "detectLanguage": .bool(true), "diarize": .bool(tellsApart)]
            : ["languageDetection": .bool(true), "speakerLabels": .bool(tellsApart)]
    }

    /// The SDK leaves out speakers and punctuation, so the words are read from the answer itself.
    static func words(_ body: Any?, of service: AIService, channel: Int) -> [SpokenWord] {
        let answer = body as? [String: Any]
        let found: [[String: Any]]?
        // AssemblyAI counts in milliseconds.
        let unit: Double
        if service == .deepgram {
            let channels = (answer?["results"] as? [String: Any])?["channels"] as? [[String: Any]]
            (found, unit) = ((channels?.first?["alternatives"] as? [[String: Any]])?.first?["words"] as? [[String: Any]], 1)
        } else {
            (found, unit) = (answer?["words"] as? [[String: Any]], 1000)
        }
        return (found ?? []).flatMap { word -> [SpokenWord] in
            guard let text = (word["punctuated_word"] ?? word["text"] ?? word["word"]) as? String, let start = word["start"] as? Double, let end = word["end"] as? Double else { return [] }
            let speaker = (word["speaker"] as? NSNumber).map { "\($0)" } ?? word["speaker"] as? String
            return [SpokenWord(text: text, type: "word", start: start / unit, end: end / unit, speaker_id: speaker, channel_index: channel),
                    SpokenWord(text: " ", type: "spacing", channel_index: channel)]
        }
    }
}

nonisolated private extension RecordingReader {
    /// One side of the recording as a file of its own.
    func side(_ channel: Int, in folder: URL) throws -> URL {
        let (raw, file) = (folder.appending(path: "\(channel).aac"), folder.appending(path: "\(channel).m4a"))
        try copy(channel, into: try RecordingFile(raw, channels: 1))
        try RecordingFile.finish(raw, into: file)
        return file
    }
}

import FluidAudio
import Foundation
import Observation

/// What Noter needs from a speech model that works without the internet.
nonisolated protocol LocalSpeechModel: Sendable {
    var facts: SpeechModelFacts { get }
    var isInstalled: Bool { get }
    /// Cancelling the task stops it. What was already downloaded may stay until `delete` and is then used by the next try.
    func download(_ progress: @escaping @Sendable (Double) -> Void) async throws
    func delete() throws
    /// Loads the model into memory. Never downloads anything.
    func engine() async throws -> any SpeechEngine
}

/// What helps to choose between models.
nonisolated struct SpeechModelFacts: Sendable {
    let id: String
    let name: String
    let maker: String
    let licence: String
    /// Bytes to download.
    let size: Int64
    /// From 1 to 5, from the numbers below and those the makers publish.
    let accuracy: Int
    let languages: String
    let goodFor: String
    /// Wrong words in a hundred, as the maker measured them on read Polish sentences (FLEURS). Nil when it did not.
    var polishErrors: Double?
    var isRecommended = false
}

/// The models of this device, run by FluidAudio on the Neural Engine. Their numbers come from the pages of the models on huggingface.co (December 2026).
nonisolated enum LocalSpeechModels {
    static var all: [any LocalSpeechModel] {
        let older: [any LocalSpeechModel] = [ParakeetModel(.ultra), ParakeetModel(.v3), ParakeetModel(.v2)]
        // The compressed ones need newer functions of Core ML.
        guard #available(macOS 15, iOS 18, *) else { return older }
        return [older[0], CohereModel(), older[1], ParakeetModel(.redux), older[2]]
    }

    static let folder = URL.applicationSupportDirectory.appending(path: "Noter/Models")

    /// Downloads exactly the files that were checked. A later change of a repository does not reach users by itself.
    static func download(_ repository: Repo, revision: String, variant: String?, to folder: URL, size: Int64, _ progress: @escaping @Sendable (Double) -> Void) async throws {
        ModelRegistry.revisionOverrides[repository.remotePath] = revision
        let limits = DownloadConfig(maxTotalBytes: size * 11 / 10)
        // The library counts the download as the first half and loading, which is not needed yet, as the second.
        try await ModelHub.download(repository, to: folder, variant: variant, config: limits) { progress(min($0.fractionCompleted * 2, 1)) }
        try Task.checkCancellation()
    }

    static func delete(_ files: URL) throws {
        guard FileManager.default.fileExists(atPath: files.path(percentEncoded: false)) else { return }
        try FileManager.default.removeItem(at: files)
    }

    /// By default the library may write what it recognised to the log.
    static func quiet() { (AppLogger.minimumLevel, AppLogger.mirrorsToConsole) = (.error, false) }
}

/// Parakeet by NVIDIA and the versions of it that moondream trained further.
nonisolated struct ParakeetModel: LocalSpeechModel {
    enum Kind { case ultra, v3, redux, v2 }

    private static let precision = ParakeetEncoderPrecision.int8
    let kind: Kind
    let folder: URL

    init(_ kind: Kind, folder: URL = LocalSpeechModels.folder) { (self.kind, self.folder) = (kind, folder) }

    var facts: SpeechModelFacts {
        let european = tr("25 European languages")
        return switch kind {
        case .ultra: SpeechModelFacts(id: "parakeet-ultra", name: "Parakeet Ultra", maker: "moondream", licence: "CC BY 4.0", size: 632_000_000, accuracy: 5, languages: european,
                                      goodFor: tr("The best choice for most people. Also hears well in noise."), polishErrors: 5.5, isRecommended: true)
        case .v3: SpeechModelFacts(id: "parakeet-v3", name: "Parakeet v3", maker: "NVIDIA", licence: "CC BY 4.0", size: 483_000_000, accuracy: 4, languages: european,
                                   goodFor: tr("Good, but Ultra makes fewer mistakes in every language."), polishErrors: 6.7)
        case .redux: SpeechModelFacts(id: "parakeet-redux", name: "Parakeet Redux", maker: "moondream", licence: "CC BY 4.0", size: 221_000_000, accuracy: 3, languages: european,
                                      goodFor: tr("The smallest one, for a disk that is almost full. Weaker in Polish and English."))
        case .v2: SpeechModelFacts(id: "parakeet-v2", name: "Parakeet v2", maker: "NVIDIA", licence: "CC BY 4.0", size: 465_000_000, accuracy: 4, languages: tr("English only"),
                                   goodFor: tr("Only for meetings in English."))
        }
    }

    private var source: (version: AsrModelVersion, repository: Repo, revision: String) {
        switch kind {
        case .ultra: (.ultra, .parakeetUltra, "95eaa59a39d4394f047a4dc5cce480388a60d1b6")
        case .v3: (.v3, .parakeetV3, "7dd20fe6b1797d35f5e3307e8b1732d9a178edfe")
        case .redux: (.redux, .parakeetRedux, "8c5ef97a29cd120dc76b354b3f22b7fec3b486f9")
        case .v2: (.v2, .parakeetV2, "ee09c569f73759e6d44c9bd16766f477b2b36d39")
        }
    }

    private var files: URL { folder.appending(path: source.repository.folderName) }

    var isInstalled: Bool { AsrModels.modelsExist(at: files, version: source.version, encoderPrecision: Self.precision) }

    func download(_ progress: @escaping @Sendable (Double) -> Void) async throws {
        // Only v3 has more than one version of its files.
        let variant = kind == .v3 ? Self.precision.rawValue : nil
        try await LocalSpeechModels.download(source.repository, revision: source.revision, variant: variant, to: folder, size: facts.size, progress)
        guard isInstalled else { throw SpeechProblem.noModel }
    }

    func delete() throws { try LocalSpeechModels.delete(files) }

    func engine() async throws -> any SpeechEngine {
        guard isInstalled else { throw SpeechProblem.noModel }
        LocalSpeechModels.quiet()
        let manager = AsrManager()
        try await manager.loadModels(try AsrModels.loadLocal(from: files, version: source.version, encoderPrecision: Self.precision))
        return Engine(manager: manager)
    }

    private struct Engine: SpeechEngine {
        let manager: AsrManager
        /// The Neural Engine does one thing at a time.
        let width = 1

        func text(of samples: [Float]) async throws -> String {
            // The model refuses less than 0.3 seconds.
            let samples = samples.count < 8_000 ? samples + [Float](repeating: 0, count: 8_000 - samples.count) : samples
            // Each piece starts from nothing: the one before it may be another person.
            var state = TdtDecoderState.make()
            return try await manager.transcribe(samples, decoderState: &state).text
        }
    }
}

/// Cohere Transcribe 2 Nano, for languages outside Europe as well.
nonisolated struct CohereModel: LocalSpeechModel {
    private static let repository = Repo.cohereTranscribe2NanoCoreml
    let folder: URL

    init(folder: URL = LocalSpeechModels.folder) { self.folder = folder }

    var facts: SpeechModelFacts {
        SpeechModelFacts(id: "cohere-nano", name: "Cohere Transcribe 2 Nano", maker: "Cohere", licence: "Apache 2.0", size: 455_000_000, accuracy: 5,
                         languages: tr("14 languages, also Arabic, Chinese, Japanese, Korean and Vietnamese"), goodFor: tr("The most accurate in English, and for languages outside Europe."))
    }

    private var files: URL { folder.appending(path: Self.repository.folderName) }
    /// The library does not tell whether a download was finished.
    private var finished: URL { files.appending(path: ".noter-complete") }

    var isInstalled: Bool { FileManager.default.fileExists(atPath: finished.path(percentEncoded: false)) }

    func download(_ progress: @escaping @Sendable (Double) -> Void) async throws {
        // "base" leaves out the part for times of words: they come from the pieces.
        try await LocalSpeechModels.download(Self.repository, revision: "e7abe35295a4d6e7cea3d8c81655f7223f10b31f", variant: "base", to: folder, size: facts.size, progress)
        try Data().write(to: finished)
    }

    func delete() throws { try LocalSpeechModels.delete(files) }

    func engine() async throws -> any SpeechEngine {
        guard isInstalled else { throw SpeechProblem.noModel }
        LocalSpeechModels.quiet()
        return Engine(models: try await CoherePipeline.loadModels(encoderDir: files, decoderDir: files, vocabDir: files, model: .transcribe2Nano, wordTimestamps: false))
    }

    private struct Engine: SpeechEngine {
        let models: CoherePipeline.LoadedModels
        let pipeline = CoherePipeline()
        let width = 1

        /// A piece is never longer than the 35 seconds the model hears at once.
        func text(of samples: [Float]) async throws -> String { try await pipeline.transcribe(audio: samples, models: models, language: nil).text }
    }
}

/// The download of a model, started and stopped only by the user.
@Observable
final class ModelDownload: Identifiable {
    enum State: Equatable { case missing, downloading(Double), installed, failed(String) }

    private(set) var state: State
    let facts: SpeechModelFacts
    var id: String { facts.id }
    @ObservationIgnored let model: any LocalSpeechModel
    @ObservationIgnored private var task: Task<Void, Never>?

    init(model: any LocalSpeechModel) {
        (self.model, facts) = (model, model.facts)
        state = model.isInstalled ? .installed : .missing
    }

    func start() {
        guard task == nil, state != .installed else { return }
        state = .downloading(0)
        task = Task {
            do {
                try await model.download { [weak self] part in Task { @MainActor in self?.show(part) } }
                state = .installed
            } catch {
                // Files of a download the user gave up are of no use. After a lost connection the next try continues them.
                if Task.isCancelled {
                    try? model.delete()
                    state = .missing
                } else {
                    state = .failed(error.localizedDescription)
                }
            }
            task = nil
        }
    }

    /// Reports can arrive late and out of order.
    private func show(_ part: Double) {
        if case .downloading(let shown) = state, part - shown >= 0.005 || part == 1 { state = .downloading(part) }
    }

    func cancel() { task?.cancel() }

    func delete() {
        guard task == nil else { return }
        do {
            try model.delete()
            state = .missing
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func finish() async { await task?.value }
}

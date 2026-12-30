import FluidAudio
import Foundation
import Observation

/// What Noter needs from a speech model that works without the internet.
nonisolated protocol LocalSpeechModel: Sendable {
    var isInstalled: Bool { get }
    /// Bytes to download, to tell the user before.
    var size: Int64 { get }
    /// Cancelling the task stops it. What was already downloaded may stay until `delete` and is then used by the next try.
    func download(_ progress: @escaping @Sendable (Double) -> Void) async throws
    func delete() throws
    /// Loads the model into memory. Never downloads anything.
    func engine() async throws -> any SpeechEngine
}

/// Parakeet v3 by NVIDIA (CC BY 4.0) for 25 European languages, run by FluidAudio on the Neural Engine.
nonisolated struct ParakeetModel: LocalSpeechModel {
    private static let repository = Repo.parakeetV3
    /// The files of this commit were checked. A later change of the repository does not reach users by itself.
    private static let revision = "7dd20fe6b1797d35f5e3307e8b1732d9a178edfe"
    private static let precision = ParakeetEncoderPrecision.int8

    let folder: URL
    let size: Int64 = 483_000_000

    init(folder: URL = .applicationSupportDirectory.appending(path: "Noter/Models")) { self.folder = folder }

    private var files: URL { folder.appending(path: Self.repository.folderName) }

    var isInstalled: Bool { AsrModels.modelsExist(at: files, version: .v3, encoderPrecision: Self.precision) }

    func download(_ progress: @escaping @Sendable (Double) -> Void) async throws {
        ModelRegistry.revisionOverrides[Self.repository.remotePath] = Self.revision
        let limits = DownloadConfig(maxTotalBytes: size * 11 / 10)
        // The library counts the download as the first half and loading, which is not needed yet, as the second.
        try await ModelHub.download(Self.repository, to: folder, variant: Self.precision.rawValue, config: limits) { progress(min($0.fractionCompleted * 2, 1)) }
        try Task.checkCancellation()
        guard isInstalled else { throw SpeechProblem.noModel }
    }

    func delete() throws {
        guard FileManager.default.fileExists(atPath: files.path(percentEncoded: false)) else { return }
        try FileManager.default.removeItem(at: files)
    }

    func engine() async throws -> any SpeechEngine {
        guard isInstalled else { throw SpeechProblem.noModel }
        // By default the library may write what it recognised to the log.
        (AppLogger.minimumLevel, AppLogger.mirrorsToConsole) = (.error, false)
        let manager = AsrManager()
        try await manager.loadModels(try AsrModels.loadLocal(from: files, version: .v3, encoderPrecision: Self.precision))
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

/// The download of the model, started and stopped only by the user.
@Observable
final class ModelDownload {
    enum State: Equatable { case missing, downloading(Double), installed, failed(String) }

    private(set) var state: State
    var size: Int64 { model.size }
    @ObservationIgnored let model: any LocalSpeechModel
    @ObservationIgnored private var task: Task<Void, Never>?

    init(model: any LocalSpeechModel) {
        self.model = model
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

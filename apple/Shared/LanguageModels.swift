import AISDKProvider
import AnthropicProvider
import Foundation
import GoogleProvider
import Observation
import OpenAICompatibleProvider
import OpenAIProvider

/// Text in, JSON of the given shape out.
nonisolated protocol LanguageModel: Sendable {
    /// Characters of input it can read at once.
    var limit: Int { get }
    func answer(_ question: LanguageQuestion) async throws -> Data
}

nonisolated struct LanguageQuestion: Sendable {
    let name: String
    let instructions: String
    let input: String
    /// JSON Schema of the answer.
    let schema: String
}

/// What can go wrong with a model on this Mac, or with what any model wrote.
nonisolated enum LocalModelProblem: LocalizedError, Equatable {
    case notRunning, noModel, notDownloaded
    case failed(status: Int)
    case badAnswer

    var errorDescription: String? {
        switch self {
        case .notRunning: tr("Ollama is not running on this Mac.")
        case .noModel: tr("Choose a model of Ollama first.")
        case .notDownloaded: tr("Ollama could not download the model.")
        case .failed(let status): tr("Ollama refused the request (\(status)).")
        case .badAnswer: tr("The model did not give a complete answer. Try again or choose a larger one.")
        }
    }
}

/// Any service in the cloud or a server of the user, through the Swift AI SDK (https://github.com/teunlao/swift-ai-sdk).
nonisolated struct CloudLanguage: LanguageModel {
    let service: AIService
    let model: String
    let key: String?
    let address: URL?
    let requests: SpeechRequests

    /// About 100 thousand tokens in the cloud. What runs on a computer of the user reads much less.
    var limit: Int { service.staysHere || service == .custom ? 60_000 : 300_000 }

    func answer(_ question: LanguageQuestion) async throws -> Data {
        do { return try await ask(question, shaped: true) } catch SpeechProblem.refused(_, status: 400, _), SpeechProblem.refused(_, status: 422, _) {
            // Services have models that do not take the shape of an answer. The instructions describe it in words too.
            return try await ask(question, shaped: false)
        }
    }

    private func ask(_ question: LanguageQuestion, shaped: Bool) async throws -> Data {
        let instructions = question.instructions + "\n\n# Answer\nOne JSON object of this JSON Schema and nothing else:\n" + question.schema
        let format = shaped ? LanguageModelV4ResponseFormat.json(schema: try JSONDecoder().decode(JSONValue.self, from: Data(question.schema.utf8)), name: question.name, description: nil) : nil
        let options = LanguageModelV4CallOptions(
            prompt: [.system(content: instructions, providerOptions: nil), .user(content: [.text(.init(text: question.input))], providerOptions: nil)],
            // Anthropic has to be told, and for a new model the SDK would ask for too little.
            maxOutputTokens: service == .anthropic ? 16_000 : nil, responseFormat: format, abortSignal: { Task.isCancelled },
            // OpenAI keeps answers for a month unless it is asked not to.
            providerOptions: service == .openAI ? ["openai": ["store": .bool(false)]] : nil)
        let result: LanguageModelV4GenerateResult
        do { result = try await provider().doGenerate(options: options) } catch let error as SpeechProblem { throw error } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            throw SpeechProblem.badAnswer(service)
        }
        // An answer that was cut off or refused is not complete.
        guard [.stop, .other, .toolCalls].contains(result.finishReason.unified) else { throw LocalModelProblem.badAnswer }
        let text = result.content.compactMap { part in if case .text(let text) = part { text.text } else { nil } }.joined()
        // Some models put the object into a block of code or say something before it.
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { throw LocalModelProblem.badAnswer }
        return Data(text[start...end].utf8)
    }

    private func provider() throws -> any LanguageModelV4 {
        let fetch = requests.fetch(isCheap: true)
        switch service {
        case .openAI: return try createOpenAI(settings: .init(apiKey: key, fetch: fetch)).responses(model)
        case .anthropic: return createAnthropic(settings: .init(apiKey: key, fetch: fetch)).messages(model)
        case .google: return try createGoogle(settings: .init(apiKey: key, fetch: fetch)).languageModel(modelId: model)
        default:
            guard let address else { throw SpeechProblem.noAddress }
            return try createOpenAICompatible(settings: .init(baseURL: address.absoluteString, name: service.rawValue, apiKey: key, fetch: fetch, supportsStructuredOutputs: service.takesSchema)).languageModel(modelId: model)
        }
    }

    /// Names of the models that the account can use for text.
    static func models(of service: AIService, key: String?, address: URL?, requests: SpeechRequests) async throws -> [String] {
        let base: URL? = switch service {
        case .anthropic: URL(string: "https://api.anthropic.com/v1")
        case .google: URL(string: "https://generativelanguage.googleapis.com/v1beta")
        default: address
        }
        guard var url = base?.appending(path: "models") else { throw SpeechProblem.noAddress }
        if service == .anthropic { url.append(queryItems: [URLQueryItem(name: "limit", value: "1000")]) }
        if service == .google { url.append(queryItems: [URLQueryItem(name: "pageSize", value: "1000")]) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        if let key {
            switch service {
            case .anthropic:
                request.setValue(key, forHTTPHeaderField: "x-api-key")
                request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            case .google: request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            default: request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
        }
        let answer = try JSONSerialization.jsonObject(with: try await requests.send(request, isCheap: true))
        // Together gives a bare list, Google calls it `models`, everybody else `data`.
        let object = answer as? [String: Any]
        guard let list = (object?["data"] ?? object?["models"] ?? answer) as? [[String: Any]] else { throw SpeechProblem.badAnswer(service) }
        let names = list.compactMap { ($0["id"] ?? $0["name"]) as? String }.map { $0.hasPrefix("models/") ? String($0.dropFirst(7)) : $0 }
        return Set(names.filter(writes)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Lists mix models for text with those for pictures, sound and search, and do not mark them.
    private static func writes(_ name: String) -> Bool {
        let name = name.lowercased()
        return !["embed", "whisper", "tts", "transcri", "audio", "image", "dall-e", "moderation", "realtime", "sora", "veo", "imagen", "rerank", "ocr", "guard", "speech", "voxtral", "flux", "diffusion", "live"]
            .contains { name.contains($0) }
    }
}

/// Models the user has installed with Ollama, https://docs.ollama.com/api. Noter talks only to this Mac.
nonisolated struct Ollama: Sendable {
    static let home = URL(string: "http://127.0.0.1:11434")!
    var address = Ollama.home
    var session = SpeechRequests.session

    private struct List: Decodable {
        struct Model: Decodable { let name: String; var remote_host: String? }
        let models: [Model]
    }

    /// Models that Ollama only passes on to its servers are left out: the promise is that nothing leaves this Mac.
    func models() async throws -> [String] {
        var request = URLRequest(url: address.appending(path: "api/tags"))
        request.timeoutInterval = 5
        let data = try await send(request)
        guard let list = try? JSONDecoder().decode(List.self, from: data) else { throw LocalModelProblem.badAnswer }
        return list.models.filter { ($0.remote_host ?? "").isEmpty && !$0.name.hasSuffix("cloud") }.map(\.name)
    }

    /// Asks Ollama to download a model from its library. The user started it and saw the size.
    func pull(_ model: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        struct Step: Decodable { var error: String?; var status: String?; var total: Double?; var completed: Double? }
        var request = URLRequest(url: address.appending(path: "api/pull"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model])
        // Large models take longer than the limit for other requests.
        request.timeoutInterval = 900
        do {
            let (lines, response) = try await session.bytes(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw LocalModelProblem.failed(status: status) }
            var isDone = false
            for try await line in lines.lines {
                guard let step = try? JSONDecoder().decode(Step.self, from: Data(line.utf8)) else { continue }
                if step.error != nil { throw LocalModelProblem.notDownloaded }
                if let total = step.total, let completed = step.completed, total > 0 { progress(completed / total) }
                if step.status == "success" { isDone = true }
            }
            guard isDone else { throw LocalModelProblem.notDownloaded }
        } catch let error as URLError {
            throw error.code == .cancelled ? CancellationError() : LocalModelProblem.notRunning
        }
    }

    func send(_ request: URLRequest) async throws -> Data {
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: request) } catch let error as URLError {
            throw error.code == .cancelled ? CancellationError() : LocalModelProblem.notRunning
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw status == 404 ? LocalModelProblem.noModel : LocalModelProblem.failed(status: status) }
        return data
    }
}

nonisolated struct OllamaLanguage: LanguageModel {
    let model: String
    var ollama = Ollama()
    /// Tokens a model may read. More would not fit in the memory of most Macs.
    private static let widest = 32_768
    /// Room for the instructions and the answer. Polish has about three letters in a token.
    var limit: Int { (Self.widest - 6_000) * 3 }

    private struct Answer: Decodable {
        struct Message: Decodable { let content: String }
        let message: Message
        var done_reason: String?
    }

    func answer(_ question: LanguageQuestion) async throws -> Data {
        // Ollama cuts a text that is too long without saying so.
        let needed = (question.instructions.count + question.input.count) / 3 + 4_096
        let window = [8192, 16_384].first { needed <= $0 } ?? Self.widest
        let body: [String: Any] = [
            "model": model, "stream": false, "format": try JSONSerialization.jsonObject(with: Data(question.schema.utf8)),
            "options": ["num_ctx": window, "temperature": 0.2],
            "messages": [["role": "system", "content": question.instructions], ["role": "user", "content": question.input]],
        ]
        var request = URLRequest(url: ollama.address.appending(path: "api/chat"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        guard let answer = try? JSONDecoder().decode(Answer.self, from: try await ollama.send(request)), answer.done_reason != "length" else { throw LocalModelProblem.badAnswer }
        return Data(answer.message.content.utf8)
    }
}

/// A model of Ollama that is worth its place, with what helps to choose.
nonisolated struct OllamaChoice: Identifiable, Sendable {
    let id: String
    let name: String
    let maker: String
    /// Bytes to download, from the library of Ollama (December 2026).
    let size: Int64
    /// From 1 to 5, by the size of the model: larger ones follow long conversations better.
    let quality: Int
    let goodFor: String

    static var all: [Self] { [
        Self(id: "llama3.2:3b", name: "Llama 3.2 3B", maker: "Meta", size: 2_020_000_000, quality: 1, goodFor: tr("For Macs with little memory. Misses details.")),
        Self(id: "qwen3.5:4b", name: "Qwen 3.5 4B", maker: "Alibaba", size: 3_320_000_000, quality: 2, goodFor: tr("Small and quick, for short meetings.")),
        Self(id: "gemma4:e4b", name: "Gemma 4 E4B", maker: "Google", size: 6_580_000_000, quality: 3, goodFor: tr("A good balance for a Mac with 16 GB.")),
        Self(id: "gemma4:12b", name: "Gemma 4 12B", maker: "Google", size: 8_020_000_000, quality: 4, goodFor: tr("Good notes in many languages.")),
        Self(id: "gpt-oss:20b", name: "gpt-oss 20B", maker: "OpenAI", size: 13_790_000_000, quality: 4, goodFor: tr("Careful, best in English.")),
        Self(id: "mistral-small:24b", name: "Mistral Small 24B", maker: "Mistral", size: 14_330_000_000, quality: 4, goodFor: tr("Strong in European languages.")),
        Self(id: "gemma4:26b", name: "Gemma 4 26B", maker: "Google", size: 18_730_000_000, quality: 5, goodFor: tr("Very good notes, for a Mac with 32 GB.")),
        Self(id: "qwen4:35b-a3b", name: "Qwen 4 35B", maker: "Alibaba", size: 36_980_000_000, quality: 5, goodFor: tr("The best here, for a Mac with 64 GB.")),
    ] }

    /// The model, the text it reads and the rest of the system have to fit together.
    func fits(memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Bool { Double(size) * 1.2 + 4e9 <= Double(memory) }
}

/// Who writes summaries and how. Keys stay with `Accounts`.
@Observable
final class LanguageSettings {
    private static let serviceKey = "languageService"
    private static let lengthKey = "summaryLength"
    private static let wishesKey = "summaryWishes"

    enum Found: Equatable { case unknown, models([String]), problem(String) }

    private(set) var service: AIService
    /// The chosen model of each service.
    private var models: [AIService: String]
    var model: String? { models[service] }
    private(set) var found = Found.unknown
    /// How much of each model Ollama has downloaded.
    private(set) var downloads: [String: Double] = [:]
    private(set) var downloadProblem: String?
    private(set) var length: SummaryLength
    private(set) var wishes: String
    @ObservationIgnored private var pulling: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let ollama: Ollama
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let defaults: UserDefaults

    init(ollama: Ollama = Ollama(), session: URLSession = SpeechRequests.session, defaults: UserDefaults = .standard) {
        (self.ollama, self.session, self.defaults) = (ollama, session, defaults)
        let saved = defaults.string(forKey: Self.serviceKey).flatMap(AIService.init) ?? .openAI
        service = AIService.language.contains(saved) ? saved : .openAI
        models = Dictionary(uniqueKeysWithValues: AIService.language.compactMap { service in defaults.string(forKey: Self.modelKey(service)).map { (service, $0) } })
        length = defaults.string(forKey: Self.lengthKey).flatMap(SummaryLength.init) ?? .normal
        wishes = defaults.string(forKey: Self.wishesKey) ?? ""
        // Their names are known, so a key is enough. The first version also had no choice for OpenAI.
        for service in [AIService.openAI, .anthropic] where models[service] == nil { models[service] = service.suggestedModels.first }
    }

    private static func modelKey(_ service: AIService) -> String { service.rawValue + "Model" }

    func use(_ service: AIService) {
        (self.service, found) = (service, .unknown)
        defaults.set(service.rawValue, forKey: Self.serviceKey)
    }

    func use(model: String) {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { return }
        models[service] = model
        defaults.set(model, forKey: Self.modelKey(service))
    }

    func use(length: SummaryLength) {
        self.length = length
        defaults.set(length.rawValue, forKey: Self.lengthKey)
    }

    func use(wishes: String) {
        self.wishes = wishes
        defaults.set(wishes, forKey: Self.wishesKey)
    }

    /// Asks the service what it has. Without a choice, or when an installed model is gone, the most fitting one is taken.
    func findModels(_ accounts: Accounts) async {
        let service = service
        let result: Found
        do {
            let models = try await list(service, accounts)
            result = .models(models)
            guard service == self.service else { return }
            if service == .ollama {
                if let first = models.first, !models.contains(model ?? "") { use(model: first) }
            } else if model == nil {
                let suggested = service.suggestedModels.lazy.compactMap { part in models.first { $0 == part } ?? models.first { $0.contains(part) } }.first
                if let suggested = suggested ?? (models.count == 1 ? models.first : nil) { use(model: suggested) }
            }
        } catch is CancellationError { return } catch { result = .problem(error.localizedDescription) }
        // The user may have chosen another service meanwhile.
        if service == self.service { found = result }
    }

    private func list(_ service: AIService, _ accounts: Accounts) async throws -> [String] {
        if service == .ollama { return try await ollama.models() }
        return try await CloudLanguage.models(of: service, key: try accounts.key(for: service), address: try accounts.address(of: service), requests: SpeechRequests(service: service, session: session))
    }

    func languageModel(_ accounts: Accounts) throws -> any LanguageModel {
        guard let model else { throw service == .ollama ? LocalModelProblem.noModel : SpeechProblem.noModelChosen(service) }
        if service == .ollama { return OllamaLanguage(model: model, ollama: ollama) }
        return CloudLanguage(service: service, model: model, key: try accounts.key(for: service), address: try accounts.address(of: service), requests: SpeechRequests(service: service, session: session))
    }

    func writer(_ accounts: Accounts) throws -> SummaryWriter { SummaryWriter(model: try languageModel(accounts), length: length, wishes: wishes) }

    // MARK: Models of Ollama

    func download(_ choice: OllamaChoice, _ accounts: Accounts) {
        guard pulling[choice.id] == nil else { return }
        (downloads[choice.id], downloadProblem) = (0, nil)
        pulling[choice.id] = Task {
            do {
                try await ollama.pull(choice.id) { [weak self] part in Task { @MainActor in self?.show(part, of: choice.id) } }
                use(model: choice.id)
            } catch is CancellationError {} catch { downloadProblem = error.localizedDescription }
            (downloads[choice.id], pulling[choice.id]) = (nil, nil)
            await findModels(accounts)
        }
    }

    /// A model comes in several files, and each counts from the beginning.
    private func show(_ part: Double, of id: String) { if downloads[id] != nil { downloads[id] = part } }

    /// What Ollama already has stays, so the next try continues.
    func cancelDownload(of id: String) { pulling[id]?.cancel() }

    func finishDownload(of id: String) async { await pulling[id]?.value }
}

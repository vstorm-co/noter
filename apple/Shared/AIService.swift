import Foundation
import Observation

/// Everybody who can turn speech into text or write about it. The names are also those of the saved keys, so they never change.
nonisolated enum AIService: String, CaseIterable, Identifiable, Sendable {
    case local, openAI, anthropic, google, openRouter, mistral, groq, xAI, deepSeek, together, fireworks, cerebras, moonshot, deepInfra, cohere
    case elevenLabs, deepgram, assemblyAI, gladia
    case ollama, lmStudio, custom

    var id: String { rawValue }

    static let speech: [Self] = [.local, .openAI, .elevenLabs, .deepgram, .assemblyAI, .google, .mistral, .groq, .xAI, .gladia, .together, .deepInfra, .custom]

    static var language: [Self] {
        let cloud: [Self] = [.openAI, .anthropic, .google, .openRouter, .mistral, .groq, .xAI, .deepSeek, .together, .fireworks, .cerebras, .moonshot, .deepInfra, .cohere]
        #if os(macOS)
        return [.ollama, .lmStudio] + cloud + [.custom]
        #else
        // Ollama and LM Studio run on a computer. From the iPhone they are a server like any other.
        return cloud + [.custom]
        #endif
    }

    var name: String {
        switch self {
        case .local: Self.localName
        case .openAI: "OpenAI"
        case .anthropic: "Anthropic"
        case .google: "Google Gemini"
        case .openRouter: "OpenRouter"
        case .mistral: "Mistral"
        case .groq: "Groq"
        case .xAI: "xAI"
        case .deepSeek: "DeepSeek"
        case .together: "Together AI"
        case .fireworks: "Fireworks AI"
        case .cerebras: "Cerebras"
        case .moonshot: "Moonshot AI"
        case .deepInfra: "DeepInfra"
        case .cohere: "Cohere"
        case .elevenLabs: "ElevenLabs"
        case .deepgram: "Deepgram"
        case .assemblyAI: "AssemblyAI"
        case .gladia: "Gladia"
        case .ollama: "Ollama"
        case .lmStudio: "LM Studio"
        case .custom: tr("Own server")
        }
    }

    private static var localName: String {
        #if os(macOS)
        tr("On this Mac")
        #else
        tr("On this iPhone")
        #endif
    }

    /// Nothing is sent away from this device.
    var staysHere: Bool { [.local, .ollama, .lmStudio].contains(self) }
    var needsKey: Bool { !staysHere && self != .custom }

    /// Where the service speaks the language of OpenAI. Nil when it has a way of its own.
    var address: URL? {
        switch self {
        case .openAI: URL(string: "https://api.openai.com/v1")
        case .openRouter: URL(string: "https://openrouter.ai/api/v1")
        case .mistral: URL(string: "https://api.mistral.ai/v1")
        case .groq: URL(string: "https://api.groq.com/openai/v1")
        case .xAI: URL(string: "https://api.x.ai/v1")
        case .deepSeek: URL(string: "https://api.deepseek.com")
        case .together: URL(string: "https://api.together.xyz/v1")
        case .fireworks: URL(string: "https://api.fireworks.ai/inference/v1")
        case .cerebras: URL(string: "https://api.cerebras.ai/v1")
        case .moonshot: URL(string: "https://api.moonshot.ai/v1")
        case .deepInfra: URL(string: "https://api.deepinfra.com/v1/openai")
        case .cohere: URL(string: "https://api.cohere.ai/compatibility/v1")
        case .lmStudio: URL(string: "http://127.0.0.1:1234/v1")
        default: nil
        }
    }

    /// The page where the user makes a key.
    var keyPage: URL? {
        switch self {
        case .openAI: URL(string: "https://platform.openai.com/api-keys")
        case .anthropic: URL(string: "https://console.anthropic.com/settings/keys")
        case .google: URL(string: "https://aistudio.google.com/apikey")
        case .openRouter: URL(string: "https://openrouter.ai/keys")
        case .mistral: URL(string: "https://console.mistral.ai/api-keys")
        case .groq: URL(string: "https://console.groq.com/keys")
        case .xAI: URL(string: "https://console.x.ai")
        case .deepSeek: URL(string: "https://platform.deepseek.com/api_keys")
        case .together: URL(string: "https://api.together.ai/settings/api-keys")
        case .fireworks: URL(string: "https://app.fireworks.ai/settings/users/api-keys")
        case .cerebras: URL(string: "https://cloud.cerebras.ai")
        case .moonshot: URL(string: "https://platform.moonshot.ai/console/api-keys")
        case .deepInfra: URL(string: "https://deepinfra.com/dash/api_keys")
        case .cohere: URL(string: "https://dashboard.cohere.com/api-keys")
        case .elevenLabs: URL(string: "https://elevenlabs.io/app/settings/api-keys")
        case .deepgram: URL(string: "https://console.deepgram.com")
        case .assemblyAI: URL(string: "https://www.assemblyai.com/app/api-keys")
        case .gladia: URL(string: "https://app.gladia.io")
        case .local, .ollama, .lmStudio, .custom: nil
        }
    }

    /// What transcribes, and what sets the service apart from the others.
    var speechFacts: (model: String, note: String)? {
        switch self {
        case .openAI: ("gpt-transcribe", tr("Accurate in most languages."))
        case .elevenLabs: ("scribe_v3", tr("Very accurate. Tells people in one room apart."))
        case .deepgram: ("nova-3", tr("Fast. Tells people in one room apart."))
        case .assemblyAI: ("universal-3-5-pro", tr("Accurate. Tells people in one room apart."))
        case .google: ("gemini-3.5-transcribe", tr("Accurate in most languages."))
        case .mistral: ("voxtral-mini-latest", tr("From a European company."))
        case .groq: ("whisper-large-v3-turbo", tr("Whisper, very fast and cheap."))
        case .xAI: ("grok-voice-transcribe-2.0", tr("Accurate in most languages."))
        case .gladia: ("", tr("From a European company."))
        case .together: ("openai/whisper-large-v3", tr("Whisper, on servers of Together AI."))
        case .deepInfra: ("openai/whisper-large-v3-turbo", tr("Whisper, at a low price."))
        default: nil
        }
    }

    /// Parts of the names of models that write good summaries, the best first. The list of the service decides which one exists.
    var suggestedModels: [String] {
        switch self {
        case .openAI: ["gpt-6-luna", "gpt-6"]
        case .anthropic: ["claude-sonnet-5-6", "claude-sonnet"]
        case .google: ["gemini-4-neon", "gemini-4", "gemini-3.5-flash"]
        case .openRouter: ["anthropic/claude-sonnet-5.6", "openai/gpt-6"]
        case .mistral: ["mistral-large-latest", "mistral-large"]
        case .groq: ["openai/gpt-oss-120b", "gpt-oss"]
        case .xAI: ["grok-4.7", "grok-4"]
        case .deepSeek: ["deepseek-v4", "deepseek-chat"]
        case .moonshot: ["kimi-k3.1", "kimi-k3"]
        case .cerebras: ["gpt-oss-120b"]
        case .cohere: ["command-a"]
        default: []
        }
    }

    /// Answers in an exact shape. The others are only told to write JSON.
    var takesSchema: Bool { ![.groq, .deepSeek, .moonshot, .deepInfra].contains(self) }
}

/// Keys of the user and the address of their own server. Speech and language share them: it is one account.
@Observable
final class Accounts {
    private static let addressKey = "customServer"

    /// Services with a key. The keys themselves are read only when they are used.
    private(set) var withKey: Set<AIService> = []
    private(set) var problem: String?
    private(set) var ownAddress: String
    @ObservationIgnored private let keys: any KeyStore
    @ObservationIgnored private let defaults: UserDefaults

    init(keys: any KeyStore = Keychain(), defaults: UserDefaults = .standard) {
        (self.keys, self.defaults) = (keys, defaults)
        ownAddress = defaults.string(forKey: Self.addressKey) ?? ""
    }

    /// Asked only by the settings, which show it.
    func findKeys() {
        attempt { withKey = Set(try AIService.allCases.filter { try !$0.staysHere && keys.hasKey(named: $0.rawValue) }) }
    }

    func save(key: String?, for service: AIService) {
        let key = key?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key != "" else { return }
        attempt {
            try keys.save(key, named: service.rawValue)
            if key == nil { withKey.remove(service) } else { withKey.insert(service) }
        }
    }

    private func attempt(_ work: () throws -> Void) {
        do {
            try work()
            problem = nil
        } catch { problem = error.localizedDescription }
    }

    func use(address: String) {
        ownAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        defaults.set(ownAddress, forKey: Self.addressKey)
    }

    /// Nil for a server of the user that works without one.
    func key(for service: AIService) throws -> String? {
        guard !service.staysHere else { return nil }
        let key = try keys.key(named: service.rawValue)
        guard key != nil || !service.needsKey else { throw SpeechProblem.noKey(service) }
        return key
    }

    func address(of service: AIService) throws -> URL? {
        guard service == .custom else { return service.address }
        guard let url = URL(string: ownAddress), ["http", "https"].contains(url.scheme), url.host() != nil else { throw SpeechProblem.noAddress }
        return url
    }
}

nonisolated extension Int64 {
    /// Bytes for people.
    /// The number and its unit stay on one line.
    var asSize: String { formatted(ByteCountFormatStyle(style: .file, locale: Language.current.locale)).replacingOccurrences(of: " ", with: "\u{a0}") }
}

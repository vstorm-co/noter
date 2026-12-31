import SwiftUI

/// Everything that a model does: transcripts, summaries, and agents that use the notes from outside.
struct IntelligenceSettings: View {
    let model: AppModel

    var body: some View {
        let (language, speech) = (model.language, model.speech)
        TranscriptionCard(speech: speech)
        Card(title: tr("Language model"), note: note(language.service)) {
            SettingRow(title: tr("Service"), detail: tr("Writes the summaries of recordings")) {
                Select(label: tr("Language model"), value: Binding(get: { language.service }, set: { language.use($0) }), options: AIService.language.map { ($0, $0.name) })
            }
            AccountRows(accounts: speech.accounts, service: language.service).id(language.service)
            LanguageModelRow(language: language, accounts: speech.accounts)
        }
        if language.service == .ollama { OllamaModels(language: language, accounts: speech.accounts) }
        SummaryCard(language: language, speech: speech)
            .task { speech.accounts.findKeys() }
        AgentsCard(model: model)
    }

    private func note(_ service: AIService) -> String {
        let check = tr("Check the result: it can be wrong.")
        return switch service {
        case .ollama: tr("Ollama is a free app that runs models on this Mac; nothing leaves it.") + " " + check
        case .lmStudio: tr("LM Studio is a free app that runs models on this Mac; nothing leaves it. Start its local server first.") + " " + check
        case .custom: tr("Transcripts are sent to your server. It has to understand the interface of OpenAI.") + " " + check
        default: tr("Transcripts are sent to \(service.name), which charges your account.") + " " + check
        }
    }
}

// MARK: Transcription

private struct TranscriptionCard: View {
    let speech: SpeechSettings

    var body: some View {
        Card(title: tr("Transcription"), note: note(speech.service)) {
            SettingRow(title: tr("Service"), detail: speech.service.speechFacts?.note) {
                Select(label: tr("Transcription"), value: Binding(get: { speech.service }, set: { speech.use($0) }), options: AIService.speech.map { ($0, $0.name) })
            }
            if speech.service != .local { AccountRows(accounts: speech.accounts, service: speech.service).id(speech.service) }
            if speech.service == .custom {
                SettingRow(title: tr("Speech model")) { SavedField(label: tr("Speech model"), value: speech.ownModel, prompt: "whisper-1") { speech.use(ownModel: $0) } }
            }
            SwitchRow(title: tr("Transcribe when a recording ends"), detail: tr("Otherwise choose it in the menu of the note"),
                      isOn: Binding(get: { speech.isAutomatic }, set: { speech.transcribeAutomatically($0) }))
        }
        if speech.service == .local {
            Card(title: tr("Speech models on this Mac"), note: tr("Dots compare accuracy, by the tests that the makers published. Models come from huggingface.co.")) {
                ForEach(speech.models) { SpeechModelRow(download: $0, isChosen: $0.id == speech.localModel) { speech.use(localModel: $0) }.settingRow() }
            }
        }
    }

    private func note(_ service: AIService) -> String {
        switch service {
        case .local: tr("Works without the internet; nothing leaves this Mac.")
        case .custom: tr("Recordings are sent to your server. It has to understand the interface of OpenAI.")
        default: tr("Recordings are sent to \(service.name), which charges your account. The key is kept in the keychain of this Mac.")
        }
    }
}

private struct SpeechModelRow: View {
    let download: ModelDownload
    let isChosen: Bool
    let choose: (String) -> Void

    var body: some View {
        let facts = download.facts
        ModelRow(name: facts.name, maker: facts.maker, quality: facts.accuracy, badge: facts.isRecommended ? tr("Best choice") : nil, text: facts.goodFor,
                 details: [facts.languages, facts.polishErrors.map { tr("about \(Int($0.rounded())) wrong words in 100 in Polish") }, facts.size.asSize, facts.licence].compactMap(\.self),
                 problem: problem, isChosen: isChosen, choose: { choose(facts.id) }) {
            switch download.state {
            case .missing: Button(tr("Download")) { start() }.buttonStyle(MainButton(quiet: !isChosen)).fixedSize()
            case .failed: Button(tr("Try again")) { start() }.buttonStyle(MainButton(quiet: !isChosen)).fixedSize()
            case .downloading(let part): Downloading(part: part) { download.cancel() }
            case .installed: Button(tr("Delete")) { download.delete() }.buttonStyle(MainButton(quiet: true)).fixedSize()
            }
        }
    }

    private var problem: String? { if case .failed(let reason) = download.state { reason } else { nil } }

    /// Whoever downloads a model wants to use it.
    private func start() {
        choose(download.id)
        download.start()
    }
}

// MARK: Rows for models

/// A model with what helps to compare it: name, dots, a verdict and facts.
private struct ModelRow<Control: View>: View {
    let name: String
    let maker: String
    let quality: Int
    var badge: String?
    var quietBadge = false
    let text: String
    let details: [String]
    var problem: String?
    let isChosen: Bool
    let choose: () -> Void
    @ViewBuilder let control: Control

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Button(action: choose) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Image(systemName: isChosen ? "checkmark.circle.fill" : "circle").font(.system(size: 16)).foregroundStyle(Color(isChosen ? \.accent : \.ring))
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(name).font(.system(size: 14, weight: .medium))
                            QualityDots(value: quality)
                            if let badge {
                                Text(badge).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color(quietBadge ? \.secondary : \.accent))
                                    .padding(.horizontal, 7).frame(height: 19).background(Color(quietBadge ? \.text : \.accent).opacity(quietBadge ? 0.07 : 0.13), in: Capsule())
                            }
                        }
                        Text(problem ?? text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                        Text(([maker] + details).joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(Color(\.secondary)).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityAddTraits(isChosen ? .isSelected : [])
            control
        }
        .padding(.vertical, 4)
    }
}

private struct QualityDots: View {
    let value: Int

    var body: some View {
        HStack(spacing: 3) { ForEach(1...5, id: \.self) { Circle().fill(Color($0 <= value ? \.text : \.ring).opacity($0 <= value ? 0.75 : 0.6)).frame(width: 6, height: 6) } }
            .accessibilityElement(children: .ignore).accessibilityLabel(tr("\(value) of 5")).help(tr("\(value) of 5"))
    }
}

private struct Downloading: View {
    let part: Double
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .trailing, spacing: 3) {
                ProgressView(value: part).frame(width: 90)
                Text(part.formatted(.percent.precision(.fractionLength(0)).locale(Language.current.locale))).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Color(\.secondary))
            }
            Button(tr("Cancel"), action: cancel).buttonStyle(MainButton(quiet: true)).fixedSize()
        }
    }
}

private struct OllamaModels: View {
    let language: LanguageSettings
    let accounts: Accounts

    var body: some View {
        Card(title: tr("Good models for Ollama"), note: language.downloadProblem ?? tr("Dots compare how well a model follows long conversations. Larger ones write better but need more memory.")) {
            ForEach(OllamaChoice.all) { choice in
                let fits = choice.fits()
                let isInstalled = installed.contains(choice.id)
                ModelRow(name: choice.name, maker: choice.maker, quality: choice.quality, badge: choice.id == best ? tr("Best for this Mac") : fits ? nil : tr("Too large for this Mac"), quietBadge: !fits,
                         text: choice.goodFor, details: [choice.size.asSize], isChosen: isInstalled && language.model == choice.id, choose: { if isInstalled { language.use(model: choice.id) } }) {
                    if let part = language.downloads[choice.id] {
                        Downloading(part: part) { language.cancelDownload(of: choice.id) }
                    } else if !isInstalled {
                        Button(tr("Download")) { language.download(choice, accounts) }.buttonStyle(MainButton(quiet: choice.id != best)).fixedSize().disabled(!fits || !isRunning)
                    }
                }
                .settingRow()
            }
        }
    }

    private var installed: [String] { if case .models(let names) = language.found { names } else { [] } }
    private var isRunning: Bool { if case .models = language.found { true } else { false } }
    private var best: String? { OllamaChoice.all.last { $0.fits() }?.id }
}

// MARK: Accounts

/// A key, and for the server of the user its address.
private struct AccountRows: View {
    let accounts: Accounts
    let service: AIService

    var body: some View {
        if service == .custom {
            SettingRow(title: tr("Server address")) { SavedField(label: tr("Server address"), value: accounts.ownAddress, prompt: "https://example.com/v1") { accounts.use(address: $0) } }
        }
        if !service.staysHere { KeyRow(accounts: accounts, service: service) }
    }
}

private struct KeyRow: View {
    let accounts: Accounts
    let service: AIService
    @State private var key = ""

    var body: some View {
        SettingRow(title: tr("\(service.name) key"), detail: accounts.problem ?? (hasKey ? tr("Saved in the keychain") : service == .custom ? tr("Only if the server asks for one") : nil)) {
            if hasKey {
                Button(tr("Remove")) { accounts.save(key: nil, for: service) }.buttonStyle(MainButton(quiet: true))
            } else {
                HStack(spacing: 10) {
                    if let page = service.keyPage { Link(tr("Get a key"), destination: page).font(.system(size: 13)).fixedSize() }
                    SecureField(tr("\(service.name) key"), text: $key, prompt: Text(tr("Paste the key"))).textFieldStyle(.plain).font(.system(size: 14)).onSubmit(save).inputSurface().frame(width: 180)
                    Button(tr("Save"), action: save).buttonStyle(MainButton()).fixedSize().disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private var hasKey: Bool { accounts.withKey.contains(service) }

    private func save() {
        accounts.save(key: key, for: service)
        if accounts.problem == nil { key = "" }
    }
}

/// Text that is saved with Return or when the field is left.
private struct SavedField: View {
    let label: String
    let value: String
    let prompt: String
    let save: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(label, text: $text, prompt: Text(verbatim: prompt)).textFieldStyle(.plain).font(.system(size: 14)).focused($focused)
            .onSubmit { save(text) }.onChange(of: focused) { if !focused, text != value { save(text) } }
            .onAppear { text = value }.onDisappear { if text != value { save(text) } }
            .inputSurface().frame(width: 260)
    }
}

// MARK: Language model

private struct LanguageModelRow: View {
    let language: LanguageSettings
    let accounts: Accounts
    @State private var choosing = false

    var body: some View {
        SettingRow(title: tr("Model"), detail: detail) {
            HStack(spacing: 10) {
                if case .problem = language.found { Button(tr("Check again")) { Task { await language.findModels(accounts) } }.buttonStyle(MainButton(quiet: true)).fixedSize() }
                Button { choosing = true } label: {
                    HStack(spacing: 8) {
                        Text(language.model ?? tr("Choose…")).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle).frame(maxWidth: 240)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Color(\.secondary))
                    }
                    .padding(.leading, 14).padding(.trailing, 11).frame(height: 32).background(Color(\.selection), in: Capsule()).contentShape(Capsule())
                }
                .buttonStyle(.press).fixedSize().accessibilityLabel(tr("Model")).accessibilityValue(language.model ?? "")
                .popover(isPresented: $choosing, arrowEdge: .bottom) {
                    ModelList(names: names, chosen: language.model) {
                        language.use(model: $0)
                        choosing = false
                    }
                }
            }
        }
        // A key or an address that was just saved brings the list.
        .task(id: Question(service: language.service, hasKey: accounts.withKey.contains(language.service), address: accounts.ownAddress)) {
            if !language.service.needsKey || accounts.withKey.contains(language.service) { await language.findModels(accounts) }
        }
    }

    private struct Question: Equatable { let service: AIService; let hasKey: Bool; let address: String }

    private var names: [String] { if case .models(let names) = language.found { names } else { [] } }

    private var detail: String? {
        switch language.found {
        case .unknown: nil
        case .problem(let text): language.service == .ollama ? text + " " + tr("Get it from ollama.com and open it.") : text
        case .models(let names): names.isEmpty ? tr("No models yet.") : tr("\(names.count) models")
        }
    }
}

/// A service can have hundreds of models, so the list is searched. A name that is not in it can be used too.
private struct ModelList: View {
    let names: [String]
    let chosen: String?
    let choose: (String) -> Void
    @State private var search = ""
    @FocusState private var focused: Bool

    var body: some View {
        let words = search.split(separator: " ")
        let found = names.filter { name in words.allSatisfy { name.localizedCaseInsensitiveContains($0) } }
        VStack(spacing: 8) {
            TextField(tr("Search or enter a name"), text: $search).textFieldStyle(.plain).font(.system(size: 14)).focused($focused).inputSurface()
                .onSubmit { if let first = found.first ?? typed { choose(first) } }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(found, id: \.self) { name in row(name, name) }
                    if let typed, !names.contains(typed) { row(typed, tr("Use “\(typed)”")) }
                }
            }
            .frame(height: 280)
        }
        .padding(10).frame(width: 340).onAppear { focused = true }
    }

    private var typed: String? {
        let text = search.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    private func row(_ name: String, _ title: String) -> some View {
        Button { choose(name) } label: {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if name == chosen { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(\.accent)) }
            }
            .padding(.horizontal, 10).frame(height: 28).background(Color(\.selection).opacity(name == chosen ? 1 : 0), in: RoundedRectangle(cornerRadius: 7, style: .continuous)).contentShape(Rectangle())
        }
        .buttonStyle(.press).accessibilityAddTraits(name == chosen ? .isSelected : [])
    }
}

// MARK: Summaries

private struct SummaryCard: View {
    let language: LanguageSettings
    let speech: SpeechSettings

    var body: some View {
        Card(title: tr("Summaries")) {
            SwitchRow(title: tr("Summary and next steps"), detail: tr("Main points by subject, decisions, open questions and tasks, above the transcript"),
                      isOn: Binding(get: { speech.summarises }, set: { speech.summarise($0) }))
            if speech.summarises {
                SettingRow(title: tr("Length")) {
                    Choice(label: tr("Length"), value: Binding(get: { language.length }, set: { language.use(length: $0) }), options: SummaryLength.allCases.map { ($0, $0.name) })
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(tr("Your instructions")).font(.system(size: 14))
                    TextField(tr("Your instructions"), text: Binding(get: { language.wishes }, set: { language.use(wishes: $0) }),
                              prompt: Text(tr("For example: always note prices and dates. My name is Anna.")), axis: .vertical)
                        .textFieldStyle(.plain).font(.system(size: 14)).lineLimit(2...6)
                        .padding(.horizontal, 12).padding(.vertical, 9).background(Color(\.text).opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .frame(maxWidth: .infinity, alignment: .leading).settingRow()
            }
        }
    }
}

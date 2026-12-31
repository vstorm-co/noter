import SwiftUI

/// Who writes transcripts and summaries, and what they need. The iPhone gives Noter only its microphone, so there is nothing to choose there.
struct RecordingSettings: View {
    let model: PhoneModel

    var body: some View {
        let (speech, language) = (model.speech, model.language)
        Form {
            Section {
                Picker(tr("Service"), selection: Binding(get: { speech.service }, set: { speech.use($0) })) { ForEach(AIService.speech) { Text($0.name).tag($0) } }
                if speech.service != .local { AccountRows(accounts: speech.accounts, service: speech.service).id(speech.service) }
                if speech.service == .custom { SavedField(label: tr("Speech model"), value: speech.ownModel, prompt: "whisper-1") { speech.use(ownModel: $0) } }
                Toggle(isOn: Binding(get: { speech.isAutomatic }, set: { speech.transcribeAutomatically($0) })) {
                    Text(tr("Transcribe when a recording ends"))
                    Text(tr("Otherwise choose it in the menu of the note")).foregroundStyle(Color(\.secondary))
                }
            } header: { Text(tr("Transcription")) } footer: { Text(note(speech.service)) }
            if speech.service == .local {
                Section {
                    ForEach(speech.models) { SpeechModelRow(download: $0, isChosen: $0.id == speech.localModel) { speech.use(localModel: $0) } }
                } header: { Text(tr("Speech models on this iPhone")) } footer: {
                    Text(tr("Dots compare accuracy, by the tests that the makers published. Models come from huggingface.co."))
                }
            }
            Section {
                Toggle(isOn: Binding(get: { speech.summarises }, set: { speech.summarise($0) })) {
                    Text(tr("Summary and next steps"))
                    Text(tr("Main points by subject, decisions, open questions and tasks, above the transcript")).foregroundStyle(Color(\.secondary))
                }
                if speech.summarises {
                    Picker(tr("Language model"), selection: Binding(get: { language.service }, set: { language.use($0) })) { ForEach(AIService.language) { Text($0.name).tag($0) } }
                    AccountRows(accounts: speech.accounts, service: language.service).id(language.service)
                    LanguageModelRow(language: language, accounts: speech.accounts)
                    Picker(tr("Length"), selection: Binding(get: { language.length }, set: { language.use(length: $0) })) { ForEach(SummaryLength.allCases) { Text($0.name).tag($0) } }
                    TextField(tr("Your instructions"), text: Binding(get: { language.wishes }, set: { language.use(wishes: $0) }),
                              prompt: Text(tr("For example: always note prices and dates. My name is Anna.")), axis: .vertical).lineLimit(2...6)
                }
            } header: { Text(tr("Summaries")) } footer: {
                if speech.summarises {
                    Text((language.service == .custom ? tr("Transcripts are sent to your server. It has to understand the interface of OpenAI.")
                        : tr("Transcripts are sent to \(language.service.name), which charges your account.")) + " " + tr("Check the result: it can be wrong."))
                }
            }
            Section {
                Label(tr("Tell everyone that you are recording. In many places the law requires that they agree."), systemImage: "person.2.wave.2")
                Label(tr("Only the microphone is recorded. iOS does not let any app record phone calls or the sound of other apps."), systemImage: "phone")
            } header: { Text(tr("Good to know")) }
            .font(.subheadline)
        }
        .scrollContentBackground(.hidden).background(Color(\.panel))
        .navigationTitle(tr("AI")).navigationBarTitleDisplayMode(.inline)
        .task { speech.accounts.findKeys() }
    }

    private func note(_ service: AIService) -> String {
        switch service {
        case .local: tr("Works without the internet; nothing leaves this iPhone.")
        case .custom: tr("Recordings are sent to your server. It has to understand the interface of OpenAI.")
        default: [service.speechFacts?.note, tr("Recordings are sent to \(service.name), which charges your account. The key is kept in the keychain of this iPhone.")].compactMap(\.self).joined(separator: " ")
        }
    }
}

private struct SpeechModelRow: View {
    let download: ModelDownload
    let isChosen: Bool
    let choose: (String) -> Void

    var body: some View {
        let facts = download.facts
        VStack(alignment: .leading, spacing: 8) {
            Button { choose(facts.id) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Image(systemName: isChosen ? "checkmark.circle.fill" : "circle").foregroundStyle(Color(isChosen ? \.accent : \.ring))
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(facts.name)
                            HStack(spacing: 3) { ForEach(1...5, id: \.self) { Circle().fill(Color($0 <= facts.accuracy ? \.text : \.ring).opacity(0.7)).frame(width: 6, height: 6) } }
                                .accessibilityElement(children: .ignore).accessibilityLabel(tr("\(facts.accuracy) of 5"))
                        }
                        if facts.isRecommended { Text(tr("Best choice")).font(.footnote.weight(.semibold)).foregroundStyle(Color(\.accent)) }
                        Text(problem ?? facts.goodFor).font(.subheadline)
                        Text([facts.maker, facts.languages, facts.polishErrors.map { tr("about \(Int($0.rounded())) wrong words in 100 in Polish") }, facts.size.asSize, facts.licence].compactMap(\.self).joined(separator: " · "))
                            .font(.footnote).foregroundStyle(Color(\.secondary))
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityAddTraits(isChosen ? .isSelected : [])
            HStack {
                if case .downloading(let part) = download.state { ProgressView(value: part) } else { Spacer() }
                button
            }
            .font(.subheadline)
        }
    }

    private var problem: String? { if case .failed(let reason) = download.state { reason } else { nil } }

    @ViewBuilder private var button: some View {
        switch download.state {
        case .missing: Button(tr("Download"), action: start).buttonStyle(.borderless).foregroundStyle(Color(\.accent))
        case .failed: Button(tr("Try again"), action: start).buttonStyle(.borderless)
        case .downloading: Button(tr("Cancel")) { download.cancel() }.buttonStyle(.borderless)
        case .installed: Button(tr("Delete")) { download.delete() }.buttonStyle(.borderless)
        }
    }

    /// Whoever downloads a model wants to use it.
    private func start() {
        choose(download.id)
        download.start()
    }
}

/// A key, and for the server of the user its address.
private struct AccountRows: View {
    let accounts: Accounts
    let service: AIService

    var body: some View {
        if service == .custom {
            SavedField(label: tr("Server address"), value: accounts.ownAddress, prompt: "https://example.com/v1") { accounts.use(address: $0) }.keyboardType(.URL)
        }
        if !service.staysHere { KeyRow(accounts: accounts, service: service) }
    }
}

private struct KeyRow: View {
    let accounts: Accounts
    let service: AIService
    @State private var key = ""

    var body: some View {
        if accounts.withKey.contains(service) {
            LabeledContent {
                Button(tr("Remove")) { accounts.save(key: nil, for: service) }.buttonStyle(.borderless)
            } label: {
                Text(tr("\(service.name) key"))
                Text(accounts.problem ?? tr("Saved in the keychain"))
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    SecureField(tr("\(service.name) key"), text: $key, prompt: Text(tr("Paste the key"))).onSubmit(save)
                    Button(tr("Save"), action: save).buttonStyle(.borderless).disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let problem = accounts.problem ?? (service == .custom ? tr("Only if the server asks for one") : nil) { Text(problem).font(.footnote).foregroundStyle(Color(\.secondary)) }
                if let page = service.keyPage { Link(tr("Get a key"), destination: page).font(.footnote).buttonStyle(.borderless) }
            }
        }
    }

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
        LabeledContent(label) {
            TextField(label, text: $text, prompt: Text(verbatim: prompt)).multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled().focused($focused)
                .onSubmit { save(text) }.onChange(of: focused) { if !focused, text != value { save(text) } }
                .onAppear { text = value }.onDisappear { if text != value { save(text) } }
        }
    }
}

private struct LanguageModelRow: View {
    let language: LanguageSettings
    let accounts: Accounts

    var body: some View {
        NavigationLink {
            ModelList(language: language, names: names)
        } label: {
            LabeledContent {
                Text(language.model ?? tr("Choose…")).lineLimit(1).truncationMode(.middle)
            } label: {
                Text(tr("Model"))
                if case .problem(let text) = language.found { Text(text) }
            }
        }
        // A key or an address that was just saved brings the list.
        .task(id: Question(service: language.service, hasKey: accounts.withKey.contains(language.service), address: accounts.ownAddress)) {
            if !language.service.needsKey || accounts.withKey.contains(language.service) { await language.findModels(accounts) }
        }
    }

    private struct Question: Equatable { let service: AIService; let hasKey: Bool; let address: String }

    private var names: [String] { if case .models(let names) = language.found { names } else { [] } }
}

/// A service can have hundreds of models, so the list is searched. A name that is not in it can be used too.
private struct ModelList: View {
    let language: LanguageSettings
    let names: [String]
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let words = search.split(separator: " ")
        let typed = search.trimmingCharacters(in: .whitespaces)
        List {
            ForEach(names.filter { name in words.allSatisfy { name.localizedCaseInsensitiveContains($0) } }, id: \.self) { row($0, $0) }
            if !typed.isEmpty, !names.contains(typed) { row(typed, tr("Use “\(typed)”")) }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(tr("Search or enter a name")))
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .navigationTitle(tr("Model")).navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ name: String, _ title: String) -> some View {
        Button {
            language.use(model: name)
            dismiss()
        } label: {
            HStack {
                Text(title).foregroundStyle(Color(\.text))
                Spacer()
                if name == language.model { Image(systemName: "checkmark").foregroundStyle(Color(\.accent)) }
            }
        }
        .accessibilityAddTraits(name == language.model ? .isSelected : [])
    }
}

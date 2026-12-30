import SwiftUI

/// Who writes transcripts and what it needs. The iPhone gives Noter only its microphone, so there is nothing to choose there.
struct RecordingSettings: View {
    let model: PhoneModel

    var body: some View {
        let speech = model.speech
        Form {
            Section {
                Picker(tr("Transcribe with"), selection: Binding(get: { speech.service }, set: { speech.use($0) })) { ForEach(SpeechService.allCases) { Text($0.name).tag($0) } }
                if speech.service == .local { ModelRow(download: speech.download) } else { KeyRow(speech: speech, service: speech.service).id(speech.service) }
                Toggle(isOn: Binding(get: { speech.isAutomatic }, set: { speech.transcribeAutomatically($0) })) {
                    Text(tr("Transcribe when a recording ends"))
                    Text(tr("Otherwise choose it in the menu of the note")).foregroundStyle(Color(\.secondary))
                }
            } header: { Text(tr("Transcription")) } footer: { Text(note(speech.service)) }
            Section {
                Toggle(isOn: Binding(get: { speech.summarises }, set: { speech.summarise($0) })) {
                    Text(tr("Summary and next steps"))
                    Text(tr("Next steps become tasks in the note")).foregroundStyle(Color(\.secondary))
                }
                if speech.summarises, speech.service != .openAI { KeyRow(speech: speech, service: .openAI) }
            } header: { Text(tr("Summary")) } footer: {
                Text(tr("The text of the transcript is sent to OpenAI, whichever service wrote it. Check the result: it can be wrong."))
            }
            Section {
                Label(tr("Tell everyone that you are recording. In many places the law requires that they agree."), systemImage: "person.2.wave.2")
                Label(tr("Only the microphone is recorded. iOS does not let any app record phone calls or the sound of other apps."), systemImage: "phone")
            } header: { Text(tr("Good to know")) }
            .font(.subheadline)
        }
        .scrollContentBackground(.hidden).background(Color(\.panel))
        .navigationTitle(tr("Recording")).navigationBarTitleDisplayMode(.inline)
        .task { speech.findKeys() }
    }

    private func note(_ service: SpeechService) -> String {
        switch service {
        case .local: tr("Works without the internet; nothing leaves this iPhone. The model is Parakeet v3 by NVIDIA (CC BY 4.0) and knows 25 European languages.")
        case .openAI, .elevenLabs: tr("Recordings are sent to \(service.name), which charges your account. The key is kept in the keychain of this iPhone.")
        }
    }
}

private struct ModelRow: View {
    let download: ModelDownload

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr("Speech model"))
                    Text(detail).font(.footnote).foregroundStyle(Color(\.secondary)).monospacedDigit()
                }
                Spacer(minLength: 12)
                button
            }
            if case .downloading(let part) = download.state { ProgressView(value: part) }
        }
    }

    @ViewBuilder private var button: some View {
        switch download.state {
        case .missing: Button(tr("Download")) { download.start() }.buttonStyle(.borderless).foregroundStyle(Color(\.accent))
        case .failed: Button(tr("Try again")) { download.start() }.buttonStyle(.borderless)
        case .downloading: Button(tr("Cancel")) { download.cancel() }.buttonStyle(.borderless)
        case .installed: Button(tr("Delete")) { download.delete() }.buttonStyle(.borderless)
        }
    }

    private var detail: String {
        let size = download.size.formatted(ByteCountFormatStyle(style: .file, locale: Language.current.locale))
        return switch download.state {
        case .missing: tr("\(size) from huggingface.co")
        case .downloading(let part): tr("\(part.formatted(.percent.precision(.fractionLength(0)).locale(Language.current.locale))) of \(size)")
        case .installed: tr("Ready, takes \(size)")
        case .failed(let reason): reason
        }
    }
}

private struct KeyRow: View {
    let speech: SpeechSettings
    let service: SpeechService
    @State private var key = ""

    var body: some View {
        if speech.withKey.contains(service) {
            LabeledContent {
                Button(tr("Remove")) { speech.save(key: nil, for: service) }.buttonStyle(.borderless)
            } label: {
                Text(tr("\(service.name) key"))
                Text(speech.keyProblem ?? tr("Saved in the keychain"))
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    SecureField(tr("\(service.name) key"), text: $key, prompt: Text(tr("Paste the key"))).onSubmit(save)
                    Button(tr("Save"), action: save).buttonStyle(.borderless).disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let problem = speech.keyProblem { Text(problem).font(.footnote).foregroundStyle(Color(\.secondary)) }
            }
        }
    }

    private func save() {
        speech.save(key: key, for: service)
        if speech.keyProblem == nil { key = "" }
    }
}

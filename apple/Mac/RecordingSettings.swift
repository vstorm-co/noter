import SwiftUI

struct RecordingSettings: View {
    let model: AppModel

    var body: some View {
        let (recorder, speech) = (model.recorder, model.speech)
        Card(title: tr("Recording"), note: tr("Use headphones in calls. Without them the microphone also hears the other people.")) {
            SwitchRow(title: tr("Record the sound of the Mac"),
                      detail: Recorder.canRecordMacAudio ? tr("Everyone else in a call. Without it only your microphone is recorded.") : tr("Needs macOS 14.4 or later"),
                      isOn: Binding(get: { recorder.recordsMacAudio && Recorder.canRecordMacAudio }, set: { recorder.recordMacAudio($0) }))
                .disabled(!Recorder.canRecordMacAudio || recorder.isActive)
        }
        Card(title: tr("Transcription"), note: note(speech.service)) {
            SettingRow(title: tr("Transcribe with")) {
                Choice(label: tr("Transcribe with"), value: Binding(get: { speech.service }, set: { speech.use($0) }), options: SpeechService.allCases.map { ($0, $0.name) })
            }
            if speech.service == .local { ModelRow(download: speech.download) } else { KeyRow(speech: speech, service: speech.service).id(speech.service) }
            SwitchRow(title: tr("Transcribe when a recording ends"), detail: tr("Otherwise choose it in the menu of the note"),
                      isOn: Binding(get: { speech.isAutomatic }, set: { speech.transcribeAutomatically($0) }))
        }
        Card(title: tr("Summary")) {
            SwitchRow(title: tr("Summary and next steps"), detail: tr("Next steps become tasks in the note"), isOn: Binding(get: { speech.summarises }, set: { speech.summarise($0) }))
            if speech.summarises {
                SettingRow(title: tr("Language model"), detail: model.language.service == .openAI ? tr("OpenAI, which gets the text of the transcript") : model.language.model ?? LocalModelProblem.noModel.errorDescription) {
                    Button(tr("Change…")) { model.settingsPart = .intelligence }.buttonStyle(MainButton(quiet: true)).fixedSize()
                }
            }
        }
        .task { speech.findKeys() }
    }

    private func note(_ service: SpeechService) -> String {
        switch service {
        case .local: tr("Works without the internet; nothing leaves this Mac. The model is Parakeet v3 by NVIDIA (CC BY 4.0) and knows 25 European languages.")
        case .openAI, .elevenLabs: tr("Recordings are sent to \(service.name), which charges your account. The key is kept in the keychain of this Mac.")
        }
    }
}

private struct ModelRow: View {
    let download: ModelDownload

    var body: some View {
        SettingRow(title: tr("Speech model"), detail: detail) {
            switch download.state {
            case .missing: Button(tr("Download")) { download.start() }.buttonStyle(MainButton())
            case .failed: Button(tr("Try again")) { download.start() }.buttonStyle(MainButton())
            case .downloading(let part):
                HStack(spacing: 12) {
                    ProgressView(value: part).frame(width: 120)
                    Button(tr("Cancel")) { download.cancel() }.buttonStyle(MainButton(quiet: true))
                }
            case .installed: Button(tr("Delete")) { download.delete() }.buttonStyle(MainButton(quiet: true))
            }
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

struct KeyRow: View {
    let speech: SpeechSettings
    let service: SpeechService
    @State private var key = ""

    var body: some View {
        SettingRow(title: tr("\(service.name) key"), detail: speech.keyProblem ?? (hasKey ? tr("Saved in the keychain") : nil)) {
            if hasKey {
                Button(tr("Remove")) { speech.save(key: nil, for: service) }.buttonStyle(MainButton(quiet: true))
            } else {
                HStack(spacing: 10) {
                    SecureField(tr("\(service.name) key"), text: $key, prompt: Text(tr("Paste the key"))).textFieldStyle(.plain).font(.system(size: 14)).onSubmit(save).inputSurface().frame(width: 200)
                    Button(tr("Save"), action: save).buttonStyle(MainButton()).fixedSize().disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private var hasKey: Bool { speech.withKey.contains(service) }

    private func save() {
        speech.save(key: key, for: service)
        if speech.keyProblem == nil { key = "" }
    }
}

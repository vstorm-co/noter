import SwiftUI

/// The language model for summaries and answers, and agents that use the notes from outside.
struct IntelligenceSettings: View {
    let model: AppModel

    var body: some View {
        let (language, speech) = (model.language, model.speech)
        Card(title: tr("Language model"), note: note(language.service)) {
            SettingRow(title: tr("Write with"), detail: tr("Summaries of recordings and answers about your notes")) {
                Choice(label: tr("Write with"), value: Binding(get: { language.service }, set: { language.use($0) }), options: LanguageService.allCases.map { ($0, $0.name) })
            }
            switch language.service {
            case .openAI: KeyRow(speech: speech, service: .openAI)
            case .ollama: OllamaRow(language: language)
            }
        }
        .task { speech.findKeys() }
        AgentsCard(model: model)
    }

    private func note(_ service: LanguageService) -> String {
        switch service {
        case .openAI: tr("Transcripts and the parts of notes found for a question are sent to OpenAI, which charges your account. Check the result: it can be wrong.")
        case .ollama: tr("Ollama is a free app that runs models on this Mac; nothing leaves it. Larger models write better but need more memory. Check the result: it can be wrong.")
        }
    }
}

private struct OllamaRow: View {
    let language: LanguageSettings

    var body: some View {
        SettingRow(title: tr("Model"), detail: detail) {
            HStack(spacing: 10) {
                if case .models(let models) = language.found, !models.isEmpty {
                    Picker(tr("Model"), selection: Binding(get: { language.model ?? "" }, set: { language.use(model: $0) })) { ForEach(models, id: \.self) { Text($0).tag($0) } }
                        .labelsHidden().fixedSize()
                } else {
                    Button(tr("Check again")) { Task { await language.findModels() } }.buttonStyle(MainButton(quiet: true)).fixedSize()
                }
            }
        }
        .task { await language.findModels() }
    }

    private var detail: String? {
        switch language.found {
        case .unknown: nil
        case .problem(let text): text + " " + tr("Get it from ollama.com and open it.")
        case .models(let models): models.isEmpty ? tr("No models yet. Install one in the Ollama app.") : nil
        }
    }
}

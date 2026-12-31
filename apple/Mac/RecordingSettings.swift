import SwiftUI

/// What is recorded and from where. Who writes it down is in `IntelligenceSettings`.
struct RecordingSettings: View {
    let model: AppModel
    @State private var inputs = AudioDevice.all(.input)
    @State private var outputs = AudioDevice.all(.output)

    var body: some View {
        let recorder = model.recorder
        Card(title: tr("Microphone")) {
            SettingRow(title: tr("Input"), detail: gone(recorder.input, inputs) ? tr("Not connected. Until it is, the microphone of the system is used.") : nil) {
                Select(label: tr("Input"), value: Binding(get: { recorder.input }, set: { recorder.use(input: $0) }), options: options(inputs, chosen: recorder.input, standard: tr("Same as system")))
            }
        }
        .disabled(recorder.isActive)
        Card(title: tr("Sound of the Mac"), note: tr("Use headphones in calls. Without them the microphone also hears the other people.")) {
            SwitchRow(title: tr("Record the sound of the Mac"),
                      detail: Recorder.canRecordMacAudio ? tr("Everyone else in a call. Without it only your microphone is recorded.") : tr("Needs macOS 14.4 or later"),
                      isOn: Binding(get: { recorder.recordsMacAudio && Recorder.canRecordMacAudio }, set: { recorder.recordMacAudio($0) }))
                .disabled(!Recorder.canRecordMacAudio)
            if Recorder.canRecordMacAudio, recorder.recordsMacAudio {
                SettingRow(title: tr("Output"), detail: gone(recorder.output, outputs) ? tr("Not connected. Until it is, everything the Mac plays is recorded.") : tr("One device leaves out what plays elsewhere, such as music on speakers")) {
                    Select(label: tr("Output"), value: Binding(get: { recorder.output }, set: { recorder.use(output: $0) }), options: options(outputs, chosen: recorder.output, standard: tr("Everything")))
                }
            }
        }
        .disabled(recorder.isActive)
        Card(title: tr("After a recording")) {
            SettingRow(title: tr("Transcription and summaries"), detail: model.speech.service.name) {
                Button(tr("Change…")) { model.settingsPart = .intelligence }.buttonStyle(MainButton(quiet: true)).fixedSize()
            }
        }
        .task {
            // The list is only read while it is seen.
            while !Task.isCancelled {
                (inputs, outputs) = (AudioDevice.all(.input), AudioDevice.all(.output))
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func gone(_ chosen: String?, _ devices: [AudioDevice]) -> Bool { chosen.map { id in !devices.contains { $0.id == id } } ?? false }

    private func options(_ devices: [AudioDevice], chosen: String?, standard: String) -> [(value: String?, name: String)] {
        [(nil, standard)] + devices.map { ($0.id, $0.name) } + (gone(chosen, devices) ? [(chosen, tr("Chosen device"))] : [])
    }
}

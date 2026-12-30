import SwiftUI

/// What is being recorded and transcribed, floating over the window.
struct RecordingBar: View {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let (recorder, transcription) = (model.recorder, model.transcription)
        VStack(spacing: 8) {
            if transcription.state != .idle { TranscriptionStatus(model: model).transition(appearing) }
            if let notice = recorder.notice { RecordingNotice(recorder: recorder, notice: notice).transition(.opacity) }
            if recorder.isActive { RecordingControls(model: model).transition(appearing) }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .smooth(duration: 0.24), value: recorder.isActive)
        .animation(.easeOut(duration: 0.12), value: recorder.notice)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .smooth(duration: 0.24), value: transcription.state == .idle)
    }

    /// The bar opens out of a point, like the button it came from.
    private var appearing: AnyTransition { reduceMotion ? .opacity : .scale(scale: 0.6, anchor: .bottom).combined(with: .opacity) }
}

private struct RecordingControls: View {
    let model: AppModel

    var body: some View {
        let recorder = model.recorder
        let paused = recorder.state == .paused
        HStack(spacing: 12) {
            Circle().fill(.red).frame(width: 9, height: 9).opacity(paused ? 0.35 : 1)
            Text(recorder.seconds.clock).font(.system(size: 13.5, weight: .medium)).monospacedDigit()
                .accessibilityLabel(paused ? tr("Recording paused") : tr("Recording")).accessibilityValue(recorder.seconds.clock)
            Waveform(levels: recorder.levels).frame(width: Waveform.width, height: 22).opacity(paused ? 0.4 : 1).accessibilityHidden(true)
            HStack(spacing: 0) {
                IconButton(symbol: paused ? "play.fill" : "pause.fill", label: paused ? tr("Continue recording") : tr("Pause recording")) {
                    Task { await paused ? recorder.resume() : recorder.pause() }
                }
                IconButton(symbol: "stop.fill", label: tr("Stop recording")) { Task { await model.finishRecording() } }.foregroundStyle(.red)
            }
            .disabled(recorder.state == .starting || recorder.state == .stopping)
        }
        .padding(.leading, 18).padding(.trailing, 5).padding(.vertical, 5).floating()
    }
}

/// One line of text with what can be done about it.
private struct FloatingMessage<Actions: View>: View {
    let text: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 10) {
            Text(text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            actions
        }
        .padding(.leading, 18).padding(.trailing, 6).padding(.vertical, 5)
        .floating(in: RoundedRectangle(cornerRadius: 22)).frame(maxWidth: 560)
    }
}

private struct TranscriptionStatus: View {
    let model: AppModel

    var body: some View {
        let transcription = model.transcription
        switch transcription.state {
        case .idle: EmptyView()
        case .transcribing(let part):
            FloatingMessage(text: tr("Transcribing")) {
                // A service that takes the whole file says nothing until the end.
                if part > 0 { ProgressView(value: part).frame(width: 120) } else { ProgressView().controlSize(.small) }
                stop
            }
        case .summarising:
            FloatingMessage(text: tr("Writing the summary")) {
                ProgressView().controlSize(.small)
                stop
            }
        case .failed(let problem, let inSettings):
            FloatingMessage(text: problem) {
                if inSettings { button(tr("Settings")) { model.openSettings(.recording) } }
                button(tr("Try again")) { transcription.tryAgain() }
                IconButton(symbol: "xmark", label: tr("Close message")) { transcription.dismiss() }
            }
        }
    }

    private var stop: some View { IconButton(symbol: "xmark", label: tr("Stop transcribing")) { model.transcription.cancel() } }

    private func button(_ name: String, _ action: @escaping () -> Void) -> some View {
        Button(name, action: action).buttonStyle(.press).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(\.accent)).fixedSize().frame(height: 34).contentShape(Rectangle())
    }
}

private struct RecordingNotice: View {
    let recorder: Recorder
    let notice: Recorder.Notice

    var body: some View {
        FloatingMessage(text: notice.text) {
            if let page = notice.settingsPage {
                Button(tr("Open Settings")) { if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(page)") { NSWorkspace.shared.open(url) } }
                    .buttonStyle(.press).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(\.accent)).fixedSize().frame(height: 34).contentShape(Rectangle())
            }
            // During a recording the message leaves when its reason does.
            if recorder.isActive {
                Color.clear.frame(width: 2, height: 34)
            } else {
                IconButton(symbol: "xmark", label: tr("Close message")) { recorder.dismissNotice() }
            }
        }
        .task(id: notice) { AccessibilityNotification.Announcement(notice.text).post() }
    }
}

private extension Recorder.Notice {
    var settingsPage: String? {
        switch self {
        case .microphoneDenied: "Privacy_Microphone"
        case .macSilent: "Privacy_ScreenCapture"
        default: nil
        }
    }
}

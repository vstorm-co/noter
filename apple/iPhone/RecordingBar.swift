import SwiftUI

/// What is being recorded and transcribed, over every screen.
struct RecordingBar: View {
    let model: PhoneModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let (recorder, transcription) = (model.recorder, model.transcription)
        VStack(spacing: 8) {
            if transcription.state != .idle { TranscriptionStatus(model: model).transition(appearing) }
            if let notice = recorder.notice { RecordingNotice(recorder: recorder, notice: notice).transition(.opacity) }
            if recorder.isActive { RecordingControls(model: model).transition(appearing) }
        }
        .padding(.horizontal, 12).padding(.bottom, recorder.isActive || recorder.notice != nil || transcription.state != .idle ? 8 : 0)
        .animation(motion, value: recorder.isActive).animation(.easeOut(duration: 0.12), value: recorder.notice)
        .animation(motion, value: transcription.state == .idle)
    }

    private var motion: Animation { reduceMotion ? .easeOut(duration: 0.12) : .smooth(duration: 0.24) }
    private var appearing: AnyTransition { reduceMotion ? .opacity : .scale(scale: 0.6, anchor: .bottom).combined(with: .opacity) }
}

private struct RecordingControls: View {
    let model: PhoneModel

    var body: some View {
        let recorder = model.recorder
        HStack(spacing: 12) {
            Circle().fill(.red).frame(width: 9, height: 9).opacity(recorder.isHeld ? 0.35 : 1)
            Text(recorder.seconds.clock).font(.body.weight(.medium)).monospacedDigit()
                .accessibilityLabel(recorder.isHeld ? tr("Recording paused") : tr("Recording")).accessibilityValue(recorder.seconds.clock)
            // A large text needs the room of the waveform more.
            ViewThatFits(in: .horizontal) {
                Waveform(levels: recorder.levels).frame(width: Waveform.width, height: 24)
                Color.clear.frame(width: 0, height: 24)
            }
            .opacity(recorder.isHeld ? 0.4 : 1).frame(maxWidth: .infinity).accessibilityHidden(true)
            HStack(spacing: 0) {
                button(recorder.isHeld ? "play.fill" : "pause.fill", recorder.isHeld ? tr("Continue recording") : tr("Pause recording")) {
                    await recorder.isHeld ? recorder.resume() : recorder.pause()
                }
                .contentTransition(.symbolEffect(.replace))
                button("stop.fill", tr("Stop recording")) { await model.stopRecording() }.foregroundStyle(.red)
            }
            .disabled(recorder.state == .starting || recorder.state == .stopping)
        }
        .padding(.leading, 20).padding(.trailing, 6).padding(.vertical, 5).glass(in: Capsule(), solid: true)
    }

    private func button(_ symbol: String, _ label: String, _ action: @escaping () async -> Void) -> some View {
        Button { Task { await action() } } label: { Image(systemName: symbol).font(.title3).frame(width: 46, height: 44).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(label)
    }
}

/// A line of text with what can be done about it.
private struct FloatingMessage<Actions: View>: View {
    let text: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 10) {
            Text(text).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true).padding(.vertical, 8)
            actions
        }
        .padding(.leading, 18).padding(.trailing, 6).padding(.vertical, 3).glass(in: RoundedRectangle(cornerRadius: 24, style: .continuous), solid: true)
    }
}

private struct MessageButton: View {
    let name: String
    let action: () -> Void
    var body: some View {
        Button(name, action: action).buttonStyle(.plain).font(.subheadline.weight(.semibold)).foregroundStyle(Color(\.accent)).fixedSize().frame(minHeight: 44).contentShape(Rectangle())
    }
}

private struct CloseButton: View {
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: "xmark").font(.footnote.weight(.semibold)).frame(width: 44, height: 44).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(Color(\.secondary)).accessibilityLabel(label)
    }
}

private struct TranscriptionStatus: View {
    let model: PhoneModel

    var body: some View {
        let transcription = model.transcription
        switch transcription.state {
        case .idle: EmptyView()
        case .transcribing(let part):
            FloatingMessage(text: tr("Transcribing")) {
                // A service that takes the whole file says nothing until the end.
                if part > 0 { ProgressView(value: part).frame(width: 90) } else { ProgressView() }
                CloseButton(label: tr("Stop transcribing")) { transcription.cancel() }
            }
        case .summarising:
            FloatingMessage(text: tr("Writing the summary")) {
                ProgressView()
                CloseButton(label: tr("Stop transcribing")) { transcription.cancel() }
            }
        case .failed(let problem, let inSettings):
            FloatingMessage(text: problem) {
                if inSettings { MessageButton(name: tr("Settings")) { model.openRecordingSettings() } } else { MessageButton(name: tr("Try again")) { transcription.tryAgain() } }
                CloseButton(label: tr("Close message")) { transcription.dismiss() }
            }
        }
    }
}

private struct RecordingNotice: View {
    let recorder: Recorder
    let notice: Recorder.Notice
    @Environment(\.openURL) private var openURL

    var body: some View {
        FloatingMessage(text: notice.text) {
            if notice == .microphoneDenied, let url = URL(string: UIApplication.openSettingsURLString) { MessageButton(name: tr("Open Settings")) { openURL(url) } }
            // During a recording the message leaves when its reason does.
            if !recorder.isActive { CloseButton(label: tr("Close message")) { recorder.dismissNotice() } }
        }
        .task(id: notice) { AccessibilityNotification.Announcement(notice.text).post() }
    }
}

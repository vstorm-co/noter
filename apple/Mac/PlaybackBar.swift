import SwiftUI

/// The recording that is being listened to, floating over the window like the one being made.
struct PlaybackBar: View {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let name = model.playback.recording {
                PlaybackControls(model: model, name: name)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.6, anchor: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .smooth(duration: 0.24), value: model.playback.recording == nil)
    }
}

private struct PlaybackControls: View {
    let model: AppModel
    let name: String
    /// Where the handle is held; the sound follows when it is let go.
    @State private var held: TimeInterval?

    var body: some View {
        let playback = model.playback
        let shown = held ?? playback.time
        HStack(spacing: 10) {
            HStack(spacing: 0) {
                IconButton(symbol: "gobackward.10", label: tr("Back 10 seconds")) { jump(to: playback.time - 10) }
                IconButton(symbol: playback.isPlaying ? "pause.fill" : "play.fill", label: playback.isPlaying ? tr("Pause playback") : tr("Continue playback")) { model.togglePlayback() }
                    .contentTransition(.symbolEffect(.replace))
            }
            Text(shown.clock).frame(minWidth: 34, alignment: .trailing)
            Slider(value: Binding(get: { shown }, set: { held = $0 }), in: 0...max(playback.duration, 0.1)) { holding in
                guard !holding, let held else { return }
                jump(to: held)
                self.held = nil
            }
            .controlSize(.mini).frame(width: 220).tint(Color(\.accent))
            .accessibilityLabel(tr("Place in the recording")).accessibilityValue(shown.clock)
            Text(playback.duration.clock).foregroundStyle(Color(\.secondary))
            HStack(spacing: 0) {
                Menu {
                    Picker(tr("Speed"), selection: Binding(get: { playback.rate }, set: { playback.rate = $0 })) {
                        ForEach(Playback.rates, id: \.self) { Text(Playback.name(of: $0)).tag($0) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                } label: { Text(Playback.name(of: playback.rate)).font(.system(size: 13, weight: .medium)).frame(minWidth: 40, minHeight: 34).contentShape(Rectangle()) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help(tr("Speed")).accessibilityLabel(tr("Speed"))
                IconButton(symbol: "xmark", label: tr("Close the recording")) { playback.close() }
            }
        }
        .font(.system(size: 13, weight: .medium)).monospacedDigit()
        .padding(5).floating()
        .onChange(of: playback.time, initial: true) { model.editor.follow(name, at: playback.time) }
        .onChange(of: model.document?.path) { model.editor.follow(name, at: playback.time) }
        .onDisappear { model.editor.follow(nil) }
    }

    private func jump(to moment: TimeInterval) { model.attemptPlayback { try $0.seek(to: moment) } }
}

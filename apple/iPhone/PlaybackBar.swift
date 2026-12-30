import SwiftUI

/// The recording that is being listened to, below its note.
struct PlaybackBar: View {
    let model: PhoneModel
    let name: String
    let editor: EditorProxy
    /// Where the handle is held; the sound follows when it is let go.
    @State private var held: TimeInterval?

    var body: some View {
        let playback = model.playback
        let shown = held ?? playback.time
        VStack(spacing: 2) {
            Slider(value: Binding(get: { shown }, set: { held = $0 }), in: 0...max(playback.duration, 0.1)) { holding in
                guard !holding, let held else { return }
                jump(to: held)
                self.held = nil
            }
            .accessibilityLabel(tr("Place in the recording")).accessibilityValue(shown.clock)
            HStack(spacing: 0) {
                Text("\(shown.clock) / \(playback.duration.clock)").font(.footnote.weight(.medium)).monospacedDigit().foregroundStyle(Color(\.secondary))
                Spacer()
                button("gobackward.10", tr("Back 10 seconds")) { jump(to: playback.time - 10) }
                button(playback.isPlaying ? "pause.fill" : "play.fill", playback.isPlaying ? tr("Pause playback") : tr("Continue playback")) { model.togglePlayback() }
                    .contentTransition(.symbolEffect(.replace))
                Menu {
                    Picker(tr("Speed"), selection: Binding(get: { playback.rate }, set: { playback.rate = $0 })) {
                        ForEach(Playback.rates, id: \.self) { Text(Playback.name(of: $0)).tag($0) }
                    }
                } label: { Text(Playback.name(of: playback.rate)).font(.subheadline.weight(.medium)).frame(minWidth: 52, minHeight: 44).contentShape(Rectangle()) }
                    .accessibilityLabel(tr("Speed"))
                button("xmark", tr("Close the recording")) { playback.close() }
            }
        }
        .foregroundStyle(Color(\.text)).tint(Color(\.accent))
        .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 2)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .padding(.horizontal, 12).padding(.bottom, 8)
        .onChange(of: playback.time, initial: true) { editor.follow(name, at: playback.time) }
        .onDisappear { editor.follow(nil) }
    }

    private func button(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.body.weight(.medium)).frame(width: 44, height: 44).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(label)
    }

    private func jump(to moment: TimeInterval) { model.attemptPlayback { try $0.seek(to: moment) } }
}

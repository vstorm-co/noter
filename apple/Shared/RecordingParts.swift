import SwiftUI

/// The real level, newest on the right.
struct Waveform: View {
    static let step: CGFloat = 4
    static let width = CGFloat(Recorder.shownLevels) * step
    let levels: [Float]

    var body: some View {
        Canvas { context, size in
            for (index, level) in levels.reversed().enumerated() {
                // Speech lies between -50 and 0 decibels. Drawn as it is measured, a quiet voice would not be seen.
                let loud = level > 0 ? max(0, min(1, 1 + 20 * log10(CGFloat(level)) / 50)) : 0
                let height = max(2, loud * size.height)
                let bar = CGRect(x: size.width - CGFloat(index + 1) * Self.step, y: (size.height - height) / 2, width: 2, height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: 1), with: .color(Color(\.secondary)))
            }
        }
    }
}

extension Recorder.Notice {
    var text: String {
        switch self {
        case .microphoneDenied: Self.denied
        case .microphoneSilent: Self.silent
        case .microphoneLost: tr("The microphone was disconnected. Noter keeps trying to start one.")
        case .interrupted: tr("A call or another app uses the microphone. Recording goes on when it is free.")
        case .macSilent: tr("No sound from the Mac so far. If somebody is speaking, allow Noter in System Settings › Privacy & Security › Screen & System Audio Recording.")
        case .macLost: tr("The sound of the Mac is not recorded any more. Noter keeps trying to start it.")
        case .macFailed(let reason): tr("Only the microphone is recorded. The sound of the Mac could not be used: \(reason)")
        case .failed(let reason): tr("Recording problem: \(reason)")
        }
    }

    #if os(macOS)
    private static var denied: String { tr("Noter cannot use the microphone. Allow it in System Settings › Privacy & Security › Microphone.") }
    private static var silent: String { tr("The microphone is silent. Check that it is not muted and that the right one is chosen in System Settings › Sound.") }
    #else
    private static var denied: String { tr("Noter cannot use the microphone. Allow it for Noter in the Settings app.") }
    private static var silent: String { tr("The microphone is silent. Check that nothing covers it.") }
    #endif
}

extension View {
    /// Shown once, before the first recording.
    func recordingReminder(_ model: some MeetingModel) -> some View {
        alert(tr("Tell the others that you are recording"), isPresented: Binding(get: { model.recordingWish != nil }, set: { if !$0 { model.recordingWish = nil } }), presenting: model.recordingWish) { wish in
            Button(tr("Start Recording")) { Task { await model.start(wish) } }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { _ in
            #if os(macOS)
            Text(tr("In many places the law requires that everyone agrees to it. Noter does not tell them for you and shows this only once."))
            #else
            Text(tr("In many places the law requires that everyone agrees to it. Noter does not tell them for you and shows this only once. The iPhone gives Noter only its microphone, so phone calls and other apps cannot be recorded."))
            #endif
        }
    }
}

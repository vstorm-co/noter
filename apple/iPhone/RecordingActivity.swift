import ActivityKit
import Foundation
import Observation

protocol RecordingDisplay: AnyObject {
    /// Nil when nothing is recorded any more.
    func show(_ state: RecordingAttributes.ContentState?) async
}

/// Shows on the locked screen that the microphone is on. It follows the recorder itself: no view is drawn while the phone is locked.
final class RecordingActivity {
    private let recorder: Recorder
    private let display: any RecordingDisplay
    private var shown: RecordingAttributes.ContentState.Phase?
    private var queue: Task<Void, Never>?
    private var renewing: Task<Void, Never>?

    init(recorder: Recorder, display: any RecordingDisplay) {
        (self.recorder, self.display) = (recorder, display)
        // One of a recording that a crash ended may still be there.
        show(nil)
        follow()
    }

    private var phase: RecordingAttributes.ContentState.Phase? {
        switch recorder.state {
        case .idle, .starting, .stopping: nil
        case .paused: .paused
        case .recording: recorder.isHeld ? .interrupted : .recording
        }
    }

    private func follow() {
        let phase = withObservationTracking { self.phase } onChange: { [weak self] in Task { @MainActor in self?.follow() } }
        guard phase != shown else { return }
        shown = phase
        show(phase)
        renewing?.cancel()
        guard phase != nil else { return }
        renewing = Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, let self else { return }
                show(self.phase)
            }
        }
    }

    private func show(_ phase: RecordingAttributes.ContentState.Phase?) {
        let state = phase.map { RecordingAttributes.ContentState(phase: $0, seconds: recorder.seconds, start: .now.addingTimeInterval(-recorder.seconds)) }
        let (previous, display) = (queue, display)
        queue = Task {
            await previous?.value
            await display.show(state)
        }
    }
}

final class SystemRecordingDisplay: RecordingDisplay {
    func show(_ state: RecordingAttributes.ContentState?) async {
        guard let state else {
            for activity in Activity<RecordingAttributes>.activities { await activity.end(nil, dismissalPolicy: .immediate) }
            return
        }
        // Renewed every minute. After a crash it says that nobody renews it, instead of counting on.
        let content = ActivityContent(state: state, staleDate: .now.addingTimeInterval(150))
        // The user can turn these off in the Settings app, and the recording goes on without one.
        if Activity<RecordingAttributes>.activities.isEmpty { _ = try? Activity.request(attributes: RecordingAttributes(), content: content) }
        for activity in Activity<RecordingAttributes>.activities { await activity.update(content) }
    }
}

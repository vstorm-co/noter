import ActivityKit
import AppIntents
import Foundation

// Buttons of the widgets. The system may run the first one in the extension; the others run in the app.
// They are not for the Shortcuts app, which has its own actions.

struct CompleteTaskIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "Complete a task"
    nonisolated static let isDiscoverable = false
    @Parameter(title: "Task") var task: String

    init() {}
    init(_ task: String) { self.task = task }

    func perform() async throws -> some IntentResult {
        try AppGroup.shared?.toggle(task)
        return .result()
    }
}

nonisolated enum QuickStart: String, Sendable { case task, note }
nonisolated enum RecordingAction: String, Sendable { case pause, resume, stop }

/// What the app does for its widgets. The extension has the buttons but none of this.
nonisolated final class AppActions: Sendable {
    let start: @MainActor (QuickStart) async -> Void
    let record: @MainActor (RecordingAction) async -> Void
    init(start: @escaping @MainActor (QuickStart) async -> Void, record: @escaping @MainActor (RecordingAction) async -> Void) { (self.start, self.record) = (start, record) }
}

struct QuickStartIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "Start writing"
    nonisolated static let isDiscoverable = false
    nonisolated static let openAppWhenRun = true
    @Parameter(title: "Thing") var thing: String
    @Dependency private var app: AppActions

    init() {}
    init(_ thing: QuickStart) { self.thing = thing.rawValue }

    @MainActor func perform() async throws -> some IntentResult {
        if let thing = QuickStart(rawValue: thing) { await app.start(thing) }
        return .result()
    }
}

/// Runs in the app without opening it, because the app has the microphone. Only an intent for recordings may turn it on again
/// while the phone is locked.
struct RecordingIntent: AudioRecordingIntent, LiveActivityIntent {
    nonisolated static let title: LocalizedStringResource = "Control the recording"
    nonisolated static let isDiscoverable = false
    @Parameter(title: "Action") var action: String
    @Dependency private var app: AppActions

    init() {}
    init(_ action: RecordingAction) { self.action = action.rawValue }

    @MainActor func perform() async throws -> some IntentResult {
        if let action = RecordingAction(rawValue: action) { await app.record(action) }
        return .result()
    }
}

/// Where a tap on the tasks leads. Only the widgets of Noter can send it: the scheme is not registered.
nonisolated enum TodayLink { static let url = URL(string: "noter://today") }

/// A recording on the locked screen and in the Dynamic Island.
nonisolated struct RecordingAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable { case recording, paused, interrupted }
        let phase: Phase
        /// Written until now, without pauses.
        let seconds: TimeInterval
        /// The clock runs from here without any updates.
        let start: Date
    }
}

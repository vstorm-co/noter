import EventKit
import Observation

/// A meeting or an all-day entry from the calendars of the Mac.
struct CalendarEvent: Identifiable, Equatable, Sendable {
    /// Each day of a repeating event has its own.
    let id: String
    let title: String
    let start: Date
    let end: Date
    var allDay = false
    var calendar = ""
    var place: String?
    var people: [String] = []
    var link: URL?

    /// Whether it takes part of the day. An event that ends at midnight does not take the next one.
    func isOn(_ day: DateInterval) -> Bool { start < day.end && (end > day.start || start >= day.start) }
}

struct EventCalendar: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let account: String
}

/// What Noter needs from the calendars of the system. It only reads them.
protocol EventSource {
    /// Asks the user only when `asking` and only the first time.
    func isAllowed(asking: Bool) async -> Bool
    func calendars() -> [EventCalendar]
    func events(in range: DateInterval, without hidden: Set<String>) async -> [CalendarEvent]
}

/// Events for Today and the calendar, off until the user turns them on.
@Observable
final class Events {
    private static let key = "calendarEvents"
    private static let hiddenKey = "hiddenCalendars"

    private(set) var isOn: Bool
    private(set) var denied = false
    private(set) var calendars: [EventCalendar] = []
    private(set) var hidden: Set<String>
    /// Grows when events have to be read again.
    private(set) var revision = 0
    @ObservationIgnored private let source: any EventSource
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var observer: (any NSObjectProtocol)?

    init(source: any EventSource, defaults: UserDefaults = .standard) {
        (self.source, self.defaults) = (source, defaults)
        isOn = defaults.bool(forKey: Self.key)
        hidden = Set(defaults.stringArray(forKey: Self.hiddenKey) ?? [])
        // Events of a new account arrive minutes after the sign-in, and others change while Noter is open.
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.isOn { self.refresh() } }
        }
    }

    /// The switch stays on without permission, so that allowing it later is enough.
    func turn(on: Bool) async {
        isOn = on
        defaults.set(on, forKey: Self.key)
        denied = on ? await !source.isAllowed(asking: true) : false
        refresh()
    }

    func show(_ calendar: EventCalendar, _ shown: Bool) {
        if shown { hidden.remove(calendar.id) } else { hidden.insert(calendar.id) }
        defaults.set(hidden.sorted(), forKey: Self.hiddenKey)
        revision += 1
    }

    /// After a change in the calendars, and when the user may be back from allowing them.
    func refresh() {
        calendars = isOn && !denied ? source.calendars() : []
        revision += 1
    }

    func events(in range: DateInterval) async -> [CalendarEvent] {
        guard isOn else { return [] }
        let allowed = await source.isAllowed(asking: false)
        if denied == allowed { denied = !allowed }
        guard allowed else { return [] }
        if calendars.isEmpty { calendars = source.calendars() }
        return await source.events(in: range, without: hidden).sorted { ($0.allDay ? 0 : 1, $0.start, $0.title) < ($1.allDay ? 0 : 1, $1.start, $1.title) }
    }
}

final class SystemEventSource: EventSource {
    private let store = EKEventStore()

    func isAllowed(asking: Bool) async -> Bool {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return true
        case .notDetermined where asking: return (try? await store.requestFullAccessToEvents()) ?? false
        default: return false
        }
    }

    func calendars() -> [EventCalendar] {
        store.calendars(for: .event).map { EventCalendar(id: $0.calendarIdentifier, title: $0.title, account: $0.source?.title ?? "") }
            .sorted { ($0.account, $0.title) < ($1.account, $1.title) }
    }

    func events(in range: DateInterval, without hidden: Set<String>) async -> [CalendarEvent] {
        let shown = store.calendars(for: .event).filter { !hidden.contains($0.calendarIdentifier) }
        // No calendars would mean all of them.
        guard !shown.isEmpty else { return [] }
        return store.events(matching: store.predicateForEvents(withStart: range.start, end: range.end, calendars: shown)).compactMap { event in
            guard event.status != .canceled, let start = event.startDate, let end = event.endDate else { return nil }
            return CalendarEvent(
                id: "\(event.calendarItemIdentifier)|\(start.timeIntervalSinceReferenceDate)", title: event.title ?? "", start: start, end: end,
                allDay: event.isAllDay, calendar: event.calendar?.title ?? "", place: event.location.flatMap { $0.isEmpty ? nil : $0 },
                people: (event.attendees ?? []).filter { !$0.isCurrentUser && $0.participantType != .room }.compactMap(\.name), link: event.url
            )
        }
    }
}

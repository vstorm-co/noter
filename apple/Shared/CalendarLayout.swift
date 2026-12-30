import Foundation
import NoterCore

/// Which days a calendar shows.
enum CalendarMode: String, CaseIterable { case day, week, month }

struct CalendarSpan: Equatable {
    var mode: CalendarMode
    var anchor: Date
    var calendar = CalendarSpan.system

    /// Weeks begin on the day set in the system, in the language of the app.
    static var system: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Language.current.locale
        calendar.firstWeekday = Calendar.current.firstWeekday
        return calendar
    }

    /// A month always has six weeks, so its rows keep their height.
    var days: [Date] {
        let (first, count): (Date, Int) = switch mode {
        case .day: (calendar.startOfDay(for: anchor), 1)
        case .week: (weekStart(anchor), 7)
        case .month: (weekStart(calendar.dateInterval(of: .month, for: anchor)?.start ?? anchor), 42)
        }
        return (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: first) }
    }

    var range: DateInterval {
        let days = days
        let last = days.last ?? anchor
        return DateInterval(start: days.first ?? anchor, end: calendar.date(byAdding: .day, value: 1, to: last) ?? last)
    }

    func moved(by step: Int) -> Self {
        var next = self
        let unit: Calendar.Component = switch mode { case .day: .day; case .week: .weekOfYear; case .month: .month }
        next.anchor = calendar.date(byAdding: unit, value: step, to: anchor) ?? anchor
        return next
    }

    func interval(_ day: Date) -> DateInterval { calendar.dateInterval(of: .day, for: day) ?? DateInterval(start: day, duration: 86400) }

    private func weekStart(_ date: Date) -> Date { calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date }
}

/// Side-by-side places for things that overlap in time.
struct DayLayout {
    struct Slot: Equatable {
        /// Minutes from midnight.
        let start: Double
        let end: Double
        var lane = 0
        var lanes = 1
    }

    /// Shorter things would have no room for their name.
    static let shortest = 26.0

    static func slots(_ times: [(start: Double, end: Double)]) -> [Slot] {
        var slots = times.map { time in
            let start = min(max(time.start, 0), 1440 - shortest)
            return Slot(start: start, end: min(max(time.end, start + shortest), 1440))
        }
        var group: [Int] = []
        var groupEnd = 0.0
        func close() {
            let lanes = (group.map { slots[$0].lane }.max() ?? 0) + 1
            for index in group { slots[index].lanes = lanes }
            group = []
        }
        for index in slots.indices.sorted(by: { (slots[$0].start, -slots[$0].end) < (slots[$1].start, -slots[$1].end) }) {
            if slots[index].start >= groupEnd { close() }
            let taken = Set(group.filter { slots[$0].end > slots[index].start }.map { slots[$0].lane })
            slots[index].lane = (0...group.count).first { !taken.contains($0) } ?? 0
            group.append(index)
            groupEnd = max(groupEnd, slots[index].end)
        }
        close()
        return slots
    }
}

/// What a calendar shows on a day.
enum CalendarItem: Identifiable, Equatable {
    case event(CalendarEvent), task(DatedTask)

    var id: String {
        switch self {
        case .event(let event): "event|" + event.id
        case .task(let item): "task|\(item.path)|\(item.task.line)|\(item.task.source)"
        }
    }
    var isAllDay: Bool {
        switch self {
        case .event(let event): event.allDay
        case .task(let item): item.task.time == nil
        }
    }
    /// Minutes of this day. A task takes half an hour on the page.
    func minutes(in day: DateInterval) -> (start: Double, end: Double) {
        switch self {
        case .event(let event): return (event.start.timeIntervalSince(day.start) / 60, event.end.timeIntervalSince(day.start) / 60)
        case .task(let item):
            let start = Self.minutes(item.task.time) ?? 0
            return (start, start + 30)
        }
    }

    static func minutes(_ time: String?) -> Double? {
        let clock = (time ?? "").split(separator: ":").compactMap { Double($0) }
        return clock.count == 2 ? clock[0] * 60 + clock[1] : nil
    }
}

extension String {
    /// Month names are lowercase in Polish, also at the start of a title.
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

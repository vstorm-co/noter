import Foundation
import NoterCore
import Testing
@testable import Noter

private final class FakeSource: EventSource {
    var allowed = false
    var answer = true
    var all: [CalendarEvent] = []
    private(set) var asked = 0
    private(set) var hidden: Set<String> = []

    func isAllowed(asking: Bool) async -> Bool {
        if asking { asked += 1; allowed = answer }
        return allowed
    }
    func calendars() -> [EventCalendar] { [EventCalendar(id: "work", title: "Work", account: "iCloud")] }
    func events(in range: DateInterval, without hidden: Set<String>) async -> [CalendarEvent] {
        self.hidden = hidden
        return all.filter { !hidden.contains($0.calendar) }
    }
}

@Suite(.serialized) struct CalendarTests {
    private func defaults() throws -> UserDefaults { try #require(UserDefaults(suiteName: "noter-calendar-\(UUID().uuidString)")) }
    private func date(_ text: String) throws -> Date {
        let format = DateFormatter()
        (format.locale, format.dateFormat) = (Locale(identifier: "en_US_POSIX"), "yyyy-MM-dd HH:mm")
        return try #require(format.date(from: text))
    }
    private func event(_ title: String, _ start: String, _ end: String, allDay: Bool = false) throws -> CalendarEvent {
        CalendarEvent(id: title, title: title, start: try date(start), end: try date(end), allDay: allDay, calendar: "work")
    }
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        return calendar
    }

    @Test func eventsAreReadOnlyAfterTheUserTurnsThemOn() async throws {
        let (source, defaults) = (FakeSource(), try defaults())
        source.all = [try event("Later", "2026-12-30 15:00", "2026-12-30 16:00"), try event("Holiday", "2026-12-30 00:00", "2026-12-31 00:00", allDay: true)]
        let events = Events(source: source, defaults: defaults)
        let range = DateInterval(start: try date("2026-12-30 00:00"), duration: 86400)
        #expect(await events.events(in: range).isEmpty)
        #expect(source.asked == 0)
        await events.turn(on: true)
        #expect(await events.events(in: range).map(\.title) == ["Holiday", "Later"])
        let work = try #require(events.calendars.first)
        events.show(work, false)
        #expect(await events.events(in: range).isEmpty)
        #expect(Events(source: source, defaults: defaults).hidden == ["work"])
    }

    @Test func refusedAccessIsReportedAndClearsAfterAllowing() async throws {
        let source = FakeSource()
        source.answer = false
        let events = Events(source: source, defaults: try defaults())
        await events.turn(on: true)
        #expect(events.isOn && events.denied)
        source.allowed = true
        source.all = [try event("A", "2026-12-30 15:00", "2026-12-30 16:00")]
        #expect(await events.events(in: DateInterval(start: try date("2026-12-30 00:00"), duration: 86400)).count == 1)
        #expect(!events.denied)
    }

    @Test func anEventEndingAtMidnightDoesNotTakeTheNextDay() throws {
        let late = try event("Late", "2026-12-30 22:00", "2026-12-31 00:00")
        let span = CalendarSpan(mode: .day, anchor: try date("2026-12-30 12:00"), calendar: calendar)
        #expect(late.isOn(span.range))
        #expect(!late.isOn(span.moved(by: 1).range))
        #expect(!late.isOn(span.moved(by: -1).range))
    }

    @Test func weeksAndMonthsStartOnTheFirstDayOfTheWeek() throws {
        let anchor = try date("2026-12-30 12:00")
        let week = CalendarSpan(mode: .week, anchor: anchor, calendar: calendar)
        #expect(week.days.map { Day.iso($0) }.first == "2026-12-28" && week.days.count == 7)
        #expect(Day.iso(week.moved(by: 1).days[0]) == "2027-01-04")
        let month = CalendarSpan(mode: .month, anchor: anchor, calendar: calendar)
        #expect(Day.iso(month.days[0]) == "2026-11-30" && month.days.count == 42)
        // The day the clocks change has 23 hours and is still one day.
        let spring = CalendarSpan(mode: .week, anchor: try date("2026-03-29 12:00"), calendar: calendar)
        #expect(Set(spring.days.map { Day.iso($0) }).count == 7)
    }

    @Test func aClickedHourIsUsedUnlessTheTextSaysOtherwise() {
        func read(_ text: String) -> QuickTask? { QuickTask.read(text, today: "2026-12-30", day: "2027-01-04", time: "14:00") }
        #expect(read("Call Ola") == QuickTask(text: "Call Ola", due: "2027-01-04", time: "14:00"))
        #expect(read("Call Ola 9:30") == QuickTask(text: "Call Ola", due: "2027-01-04", time: "09:30"))
        #expect(read("Call Ola tomorrow") == QuickTask(text: "Call Ola", due: "2026-12-31", time: nil))
        #expect(read("  ") == nil)
    }

    @Test func overlappingThingsStandSideBySide() {
        let slots = DayLayout.slots([(540, 600), (570, 630), (600, 660), (720, 725), (1430, 1500)])
        #expect(slots.map(\.lane) == [0, 1, 0, 0, 0])
        #expect(slots.map(\.lanes) == [2, 2, 2, 1, 1])
        #expect(slots[3].end - slots[3].start == DayLayout.shortest)
        #expect(slots[4].end == 1440 && slots[4].end - slots[4].start == DayLayout.shortest)
    }

    @Test func aMeetingNoteIsMadeOnceAndFoundAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "noter-calendar-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let saved = UserDefaults.standard.string(forKey: Preference.vault)
        let data = try AppModel.dataFolder(for: folder)
        defer {
            UserDefaults.standard.set(saved, forKey: Preference.vault)
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(atPath: data)
        }
        let model = AppModel()
        await model.open(folder)
        var meeting = try event("Plan: Q1/Q2", "2026-12-30 15:00", "2026-12-30 16:00")
        meeting.people = ["Ola", "Jan"]
        #expect(model.meetingNote(for: meeting) == nil)
        await model.openMeetingNote(for: meeting)
        let path = try #require(model.document?.path)
        #expect(model.document?.body.contains("Ola, Jan") == true)
        #expect(model.meetingNote(for: meeting) == path)
        await model.openMeetingNote(for: meeting)
        #expect(model.allNotes.count == 1)

        // The next one starts with what this one left open.
        #expect(await model.change(path) { $0 + "- [ ] Send the offer 📅 2027-01-02\n- [x] Book a room\n" })
        let next = try event("Plan: Q1/Q2", "2027-01-06 15:00", "2027-01-06 16:00")
        #expect(model.lastMeetingNote(before: meeting) == nil && model.lastMeetingNote(before: next) == path)
        await model.openMeetingNote(for: next)
        let text = try #require(model.document?.body)
        #expect(text.contains("[[\(AppModel.title(of: path))]]") && text.contains("\n- Send the offer\n"))
        #expect(!text.contains("Book a room") && !text.contains("2027-01-02"))
        #expect(model.lastMeetingNote(before: try event("Plan", "2027-01-06 15:00", "2027-01-06 16:00")) == nil)
    }
}

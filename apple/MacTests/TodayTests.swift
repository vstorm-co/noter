import AppKit
import NoterCore
import SwiftUI
import Testing
@testable import Noter

/// Opens a temporary folder and puts the user's own setting back.
@MainActor func withVault(_ files: [String: String], _ work: (AppModel, URL) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "noter-today-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for (name, text) in files {
        let file = folder.appending(path: name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }
    let saved = UserDefaults.standard.string(forKey: Preference.vault)
    let data = try AppModel.dataFolder(for: folder)
    defer {
        UserDefaults.standard.set(saved, forKey: Preference.vault)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(atPath: data)
    }
    let model = AppModel()
    await model.open(folder)
    try await work(model, folder)
}

@Suite(.serialized) struct TodayTests {
    private func disk(_ folder: URL, _ name: String) -> String? { try? String(contentsOf: folder.appending(path: name), encoding: .utf8) }

    @Test func aCompletedTaskStaysForAMomentAndCanBeUndone() async throws {
        let today = Day.iso()
        let text = "- [ ] Raz 📅 \(today)\n- [ ] Dwa 📅 \(today)\n"
        try await withVault(["a.md": text]) { model, folder in
            let tasks = TodayTasks(model: model, pause: .seconds(60))
            #expect(tasks.rows.map(\.item.task.text) == ["Raz", "Dwa"])
            let ids = tasks.rows.map(\.id)
            tasks.toggle(tasks.rows[0])
            #expect(tasks.rows.map { $0.finished != nil } == [true, false])
            await tasks.settle()
            #expect(disk(folder, "a.md") == "- [x] Raz 📅 \(today) ✅ \(today)\n- [ ] Dwa 📅 \(today)\n")
            #expect(tasks.rows.map(\.id) == ids)
            tasks.toggle(tasks.rows[0])
            await tasks.settle()
            #expect(disk(folder, "a.md") == text)
            #expect(tasks.rows.allSatisfy { $0.finished == nil } && tasks.notice == nil)
        }
    }

    /// The next letter typed would rename the note.
    @Test func leavingTodayDoesNotSelectTheTitleOfTheNote() async throws {
        try await withVault(["a.md": "tekst\n"]) { model, _ in
            await model.show("a.md")
            model.place = .today
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: MainView(model: model))
            window.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(200))
            func field(in view: NSView) -> NSTextField? { view as? NSTextField ?? view.subviews.lazy.compactMap(field).first }
            window.makeFirstResponder(try #require(window.contentView.flatMap(field)))
            model.place = .all
            try await Task.sleep(for: .milliseconds(400))
            #expect(window.firstResponder is MarkdownTextView || window.firstResponder === window, "\(String(describing: window.firstResponder))")
        }
    }

    @Test func aCompletedTaskLeavesAfterThePause() async throws {
        try await withVault(["a.md": "- [ ] Raz 📅 \(Day.iso())\n"]) { model, _ in
            let tasks = TodayTasks(model: model, pause: .milliseconds(1))
            tasks.toggle(tasks.rows[0])
            await tasks.settle()
            for _ in 0..<200 where !tasks.rows.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
            #expect(tasks.rows.isEmpty)
            #expect(tasks.notice != nil)
        }
    }

    /// Each repeating task adds a line, so the tasks below it move while the next clicks are waiting.
    @Test func quickClicksOnRepeatingTasksAllCount() async throws {
        let today = Day.iso()
        let text = (1...4).map { "- [ ] Nawyk \($0) 🔁 every month 📅 \(today)\n" }.joined()
        try await withVault(["a.md": text]) { model, folder in
            let tasks = TodayTasks(model: model, pause: .seconds(60))
            for row in tasks.rows { tasks.toggle(row) }
            await tasks.settle()
            #expect(model.message == nil)
            let done = try #require(disk(folder, "a.md"))
            #expect(done.components(separatedBy: "- [x]").count == 5)
            #expect(done.components(separatedBy: "- [ ]").count == 5)
            for row in tasks.rows { tasks.toggle(row) }
            await tasks.settle()
            #expect(model.message == nil)
            #expect(disk(folder, "a.md") == text)
        }
    }

    @Test func unsavedWritingInTheOpenNoteStays() async throws {
        let today = Day.iso()
        try await withVault(["a.md": "Wstęp\n- [ ] Raz 📅 \(today)\n\nKoniec\n"]) { model, folder in
            let item = try #require(model.tasks.first)
            model.edited("Wstęp\n- [ ] Raz 📅 \(today)\n\nKoniec dopisany\n")
            let change = await model.complete(item)
            #expect(change != nil)
            let want = "Wstęp\n- [x] Raz 📅 \(today) ✅ \(today)\n\nKoniec dopisany\n"
            #expect(model.document?.body == want)
            #expect(model.document?.conflict == nil)
            #expect(disk(folder, "a.md") == want)
        }
    }

    @Test func aTaskChangedElsewhereIsRefusedAndTheListRefreshed() async throws {
        let today = Day.iso()
        try await withVault(["a.md": "- [ ] Raz 📅 \(today)\n"]) { model, folder in
            let item = try #require(model.tasks.first)
            let other = "- [ ] Inne 📅 \(today)\n- [ ] Raz 📅 \(today)\n"
            try other.write(to: folder.appending(path: "a.md"), atomically: true, encoding: .utf8)
            #expect(await model.complete(item) == nil)
            #expect(model.message != nil)
            #expect(disk(folder, "a.md") == other)
            #expect(model.tasks.count == 2)
        }
    }

    @Test func movingAndAddingTasks() async throws {
        let (today, tomorrow) = (Day.iso(), Day.iso(adding: 1))
        try await withVault(["a.md": "- [ ] Raz 📅 \(today)\n"]) { model, folder in
            let tasks = TodayTasks(model: model)
            tasks.move(tasks.rows[0].item, to: tomorrow)
            await tasks.settle()
            #expect(disk(folder, "a.md") == "- [ ] Raz 📅 \(tomorrow)\n")
            tasks.undo(try #require(tasks.notice).id)
            await tasks.settle()
            #expect(disk(folder, "a.md") == "- [ ] Raz 📅 \(today)\n")
            let quick = try #require(QuickTask.read("Wyślij ofertę jutro 15:00", today: today))
            #expect(await model.add(quick))
            #expect(disk(folder, "Tasks.md") == "- [ ] Wyślij ofertę 📅 \(tomorrow) 🕒 15:00\n")
            #expect(model.tasks.count == 2)
        }
    }

    @Test func openingATaskPutsTheCaretOnItsLine() async throws {
        let filler = String(repeating: "Wiersz tekstu.\n", count: 200)
        try await withVault(["a.md": "inna", "b.md": "---\na: 1\n---\n\(filler)- [ ] Raz 📅 \(Day.iso())\nkoniec\n"]) { model, _ in
            await model.open(try #require(model.tasks.first))
            #expect(model.document?.path == "b.md")
            #expect(model.editor.line == 200)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: MainView(model: model))
            window.layoutIfNeeded()
            for _ in 0..<20 { try await Task.sleep(for: .milliseconds(10)) }
            let view = try #require(model.editor.textView)
            let line = (view.string as NSString).lineRange(for: view.selectedRange())
            #expect((view.string as NSString).substring(with: line).hasPrefix("- [ ] Raz"))
            #expect(model.editor.line == nil)
            let glyphs = try #require(view.layoutManager).glyphRange(forCharacterRange: line, actualCharacterRange: nil)
            let area = try #require(view.layoutManager).boundingRect(forGlyphRange: glyphs, in: try #require(view.textContainer))
            #expect(view.visibleRect.intersects(area))
            window.contentView = nil
        }
    }

    @Test func daysUseTheLocalDate() throws {
        let late = try #require(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 0, minute: 10)))
        #expect(Day.iso(late) == "2026-12-31")
        #expect(Day.iso(late, adding: 1) == "2027-01-01")
        #expect(Day.nextMonday(after: late) == "2027-01-04")
    }
}

@MainActor private final class FakeCenter: ReminderCenter {
    var allowed = true
    var fails = false
    private(set) var asked = 0
    private(set) var sets: [[Reminder]] = []

    func isAllowed(asking: Bool) async throws -> Bool {
        if asking { asked += 1 }
        return allowed
    }

    func replace(with reminders: [Reminder]) async throws {
        if fails { throw CocoaError(.featureUnsupported) }
        sets.append(reminders)
    }
}

/// The user's own switch is neither read nor changed, and nothing stays on disk.
private nonisolated final class MemoryDefaults: UserDefaults {
    private var on = false
    override func bool(forKey key: String) -> Bool { on }
    override func set(_ value: Bool, forKey key: String) { on = value }
}

struct RemindersTests {
    private let now = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 12))!

    private func task(_ text: String, _ due: String?, _ time: String?) -> DatedTask {
        DatedTask(path: "a.md", title: "a", task: Checkbox(line: 0, text: text, done: false, due: due, time: time, repeats: nil, source: text))
    }

    @Test func nothingIsAskedOrSetUntilTheSwitchIsOn() async {
        let defaults = MemoryDefaults()
        let center = FakeCenter()
        let reminders = Reminders(center: center, defaults: defaults)
        await reminders.update([task("a", "2026-12-29", "15:00")], now: now)
        #expect(!reminders.isOn && center.asked == 0 && center.sets.isEmpty)
    }

    @Test func remindersFollowTheTasksAndTheSwitch() async {
        let defaults = MemoryDefaults()
        let center = FakeCenter()
        let reminders = Reminders(center: center, defaults: defaults)
        await reminders.turn(on: true)
        #expect(center.asked == 1)
        #expect(Reminders(center: center, defaults: defaults).isOn)
        let tasks = [task("a", "2026-12-29", "15:00")]
        await reminders.update(tasks, now: now)
        await reminders.update(tasks, now: now)
        #expect(center.sets.map(\.count) == [1])
        await reminders.update([task("a", "2026-12-30", "15:00")], now: now)
        #expect(center.sets.last?.first?.date.day == 30)
        await reminders.turn(on: false)
        #expect(center.sets.last == [])
        #expect(!Reminders(center: center, defaults: defaults).isOn)
    }

    @Test func aRefusedPermissionIsShownUntilItIsGiven() async {
        let defaults = MemoryDefaults()
        let center = FakeCenter()
        center.allowed = false
        let reminders = Reminders(center: center, defaults: defaults)
        await reminders.turn(on: true)
        await reminders.update([], now: now)
        #expect(reminders.problem == .denied && center.sets.isEmpty)
        center.allowed = true
        await reminders.update([task("a", "2026-12-29", "15:00")], now: now)
        #expect(reminders.problem == nil && center.sets.map(\.count) == [1])
        center.fails = true
        await reminders.update([], now: now)
        #expect(reminders.problem != nil)
    }
}

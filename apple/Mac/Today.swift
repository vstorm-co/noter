import AppKit
import NoterCore
import SwiftUI

/// Days as ISO text in the user's time zone, the form used in notes and by the core.
enum Day {
    private static let calendar = Calendar(identifier: .gregorian)

    static func iso(_ date: Date = .now, adding days: Int = 0) -> String {
        let day = calendar.dateComponents([.year, .month, .day], from: calendar.date(byAdding: .day, value: days, to: date) ?? date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    static func nextMonday(after date: Date = .now) -> String {
        iso(calendar.nextDate(after: date, matching: DateComponents(weekday: 2), matchingPolicy: .nextTime) ?? date)
    }

    static func date(_ iso: String?) -> Date {
        let parts = (iso ?? "").split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return .now }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) ?? .now
    }

    /// "today 15:00", "Friday" or "12 Jan".
    static func label(_ iso: String, time: String? = nil) -> String {
        let parts = iso.split(separator: "-").map(String.init)
        guard parts.count == 3 else { return iso }
        return MarkdownStyle.dateLabel(year: parts[0], month: parts[1], day: parts[2], time: time) ?? iso
    }
}

extension QuickTask {
    /// Words that say no day or hour take the given ones. Nil without any text.
    static func read(_ text: String, today: String, day: String? = nil, time: String? = nil) -> Self? {
        guard let phrase = (try? readQuickPhrase(input: text, today: today)) ?? nil else { return nil }
        return Self(text: phrase.text, due: phrase.due ?? day ?? today, time: phrase.time ?? (phrase.due == nil ? time : nil))
    }
}

extension AppModel {
    func open(_ item: DatedTask) async {
        await show(item.path)
        guard let document, document.path == item.path else { return }
        editor.line = Int(item.task.line) - document.frontmatter.unicodeScalars.count { $0 == "\n" }
        place = .all
    }
}

extension EditorCoordinator {
    func reveal(line: Int) {
        let text = textView.string as NSString
        var (start, end) = (0, 0)
        for _ in 0..<max(line, 0) where start < text.length { start = NSMaxRange(text.lineRange(for: NSRange(location: start, length: 0))) }
        text.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: start, length: 0))
        let caret = NSRange(location: end, length: 0)
        textView.setSelectedRange(caret)
        // The editor gets its window and size only after this update.
        DispatchQueue.main.async { [textView, column] in
            textView.window?.makeFirstResponder(textView)
            column.layoutSubtreeIfNeeded()
            guard let layout = textView.layoutManager, let container = textView.textContainer else { return }
            layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: caret.location))
            let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: start, length: end - start), actualCharacterRange: nil)
            let area = layout.boundingRect(forGlyphRange: glyphs, in: container)
            // Some text around the line shows where it belongs.
            textView.scrollToVisible(area.insetBy(dx: 0, dy: -160))
        }
    }
}

/// Rows of Today, including finished ones that have not left yet.
@Observable
final class TodayTasks {
    struct Row: Identifiable {
        let id: String
        let item: DatedTask
        /// Set when the task was just completed here.
        let finished: UUID?
    }

    struct Notice: Equatable {
        let id: UUID
        let text: String
    }

    private struct Leaving {
        let id: UUID
        let item: DatedTask
    }

    private let model: AppModel
    private let pause: Duration
    private var leaving: [Leaving] = []
    /// Missing while the file is being changed.
    private var changes: [UUID: TaskChange] = [:]
    var notice: Notice?
    @ObservationIgnored private var queue: Task<Void, Never>?

    init(model: AppModel, pause: Duration = .seconds(1.4)) { (self.model, self.pause) = (model, pause) }

    var rows: [Row] {
        var open = model.tasks
        for row in leaving where changes[row.id] == nil {
            if let at = Self.index(of: row.item, in: open) { open.remove(at: at) }
        }
        let all = open.map { (item: $0, finished: UUID?.none) } + leaving.map { ($0.item, $0.id) }
        var seen: [String: Int] = [:]
        return all.sorted { Self.order($0.item) < Self.order($1.item) }.map { item, finished in
            // Not the line number: it moves when a task above repeats.
            let name = "\(item.path)|\(item.task.source)"
            seen[name, default: 0] += 1
            return Row(id: "\(name)|\(seen[name, default: 0])", item: item, finished: finished)
        }
    }

    /// The order of the core, for putting finished rows back where they were.
    private static func order(_ item: DatedTask) -> (String, String, String, UInt32) {
        (item.task.due ?? "", item.task.time ?? "~", item.path, item.task.line)
    }

    private static func index(of item: DatedTask, in tasks: [DatedTask]) -> Int? {
        tasks.firstIndex(of: item) ?? tasks.firstIndex { $0.path == item.path && $0.task.source == item.task.source }
    }

    func toggle(_ row: Row) {
        if let finished = row.finished { undo(finished) } else { complete(row.item) }
    }

    private func complete(_ item: DatedTask) {
        let id = UUID()
        leaving.append(Leaving(id: id, item: item))
        enqueue { [self] in
            guard let change = await model.complete(current(item)) else { return leaving.removeAll { $0.id == id } }
            record(change, as: id, text: tr("Completed: \(item.task.text)"))
            Task {
                try? await Task.sleep(for: pause)
                leaving.removeAll { $0.id == id }
            }
        }
    }

    func move(_ item: DatedTask, to due: String) {
        enqueue { [self] in
            guard let change = await model.move(current(item), to: due) else { return }
            record(change, as: UUID(), text: "\(item.task.text) · \(Day.label(due))")
        }
    }

    func undo(_ id: UUID) {
        enqueue { [self] in
            guard let change = changes.removeValue(forKey: id) else { return }
            if await model.undo(change) { shift(below: change, by: -Int(change.addedLines)) }
            leaving.removeAll { $0.id == id }
            if notice?.id == id { notice = nil }
        }
    }

    /// Several quick clicks change one note after another, and each needs the line numbers left by the previous one.
    private func enqueue(_ work: @escaping () async -> Void) {
        let previous = queue
        queue = Task {
            await previous?.value
            await work()
        }
    }

    func settle() async { await queue?.value }

    private func current(_ item: DatedTask) -> DatedTask {
        Self.index(of: item, in: model.tasks).map { model.tasks[$0] } ?? item
    }

    private func record(_ change: TaskChange, as id: UUID, text: String) {
        shift(below: change, by: Int(change.addedLines))
        changes[id] = change
        notice = Notice(id: id, text: text)
    }

    private func shift(below change: TaskChange, by lines: Int) {
        guard lines != 0 else { return }
        for (id, other) in changes where other.path == change.path && other.line > change.line {
            changes[id]?.line = UInt32(Int(other.line) + lines)
        }
    }
}

struct TodayView: View {
    let model: AppModel
    @State private var tasks: TodayTasks
    @State private var today = Day.iso()
    @State private var events: [CalendarEvent] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: AppModel) {
        self.model = model
        _tasks = State(initialValue: TodayTasks(model: model))
    }

    var body: some View {
        let rows = tasks.rows
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header
                QuickAdd(model: model, today: today)
                if let problem = model.reminders.problem { ReminderProblem(problem: problem) }
                agenda
                group(tr("Overdue"), rows.filter { ($0.item.task.due ?? "") < today })
                group(tr("Today"), rows.filter { $0.item.task.due == today })
                group(tr("Next 7 days"), rows.filter { ($0.item.task.due ?? "") > today })
                if rows.isEmpty, events.isEmpty {
                    EmptyState(symbol: "sun.max", title: tr("Nothing is due in the next 7 days"), detail: tr("Add a task above, or a date next to a checkbox in a note.")).padding(.top, 60)
                }
            }
            .animation(reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.26), value: rows.map(\.id))
            .frame(maxWidth: 580, alignment: .leading).padding(.horizontal, 44).padding(.top, 60).padding(.bottom, 90).frame(maxWidth: .infinity)
        }
        .background(PaneBackground(color: \.content, from: .window))
        .overlay(alignment: .bottom) { if model.message == nil { undoBar } }
        .task(id: "\(today)|\(model.events.revision)") {
            let day = CalendarSpan(mode: .day, anchor: Day.date(today)).range
            events = await model.events.events(in: day)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            today = Day.iso()
            Task { await model.reload() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // The user may be back from allowing notifications in System Settings.
            if model.reminders.problem != nil { Task { await model.updateReminders() } }
            if model.events.isOn { model.events.refresh() }
        }
    }

    /// What is in the calendars of the Mac today. Finished meetings stay, only quieter.
    @ViewBuilder private var agenda: some View {
        if model.events.isOn, model.events.denied { EventsProblem() }
        if !events.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text(tr("Calendar")).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(\.secondary)).padding(.bottom, 8)
                ForEach(events) { AgendaRow(model: model, event: $0) }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(tr("Today")).font(.system(size: 30, weight: .bold)).tracking(-0.6)
                Text(Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Language.current.locale))).font(.system(size: 15)).foregroundStyle(Color(\.secondary))
            }
            Spacer()
            Menu {
                Toggle(tr("Remind me about tasks with a time"), isOn: Binding(get: { model.reminders.isOn }, set: { on in
                    Task {
                        await model.reminders.turn(on: on)
                        await model.updateReminders()
                    }
                }))
                Toggle(tr("Show events from my calendars"), isOn: Binding(get: { model.events.isOn }, set: { on in Task { await model.events.turn(on: on) } }))
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 14.5)).frame(width: 34, height: 34).contentShape(Circle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help(tr("More")).accessibilityLabel(tr("More"))
        }
    }

    @ViewBuilder private func group(_ title: String, _ rows: [TodayTasks.Row]) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(\.secondary)).padding(.bottom, 8)
                ForEach(rows) { row in
                    TaskRow(row: row, today: today, toggle: { tasks.toggle(row) }, move: { tasks.move(row.item, to: $0) },
                            open: { Task { await model.open(row.item) } })
                        .transition(.opacity)
                }
            }
        }
    }

    @ViewBuilder private var undoBar: some View {
        if let notice = tasks.notice {
            UndoBar(text: notice.text, id: notice.id) { tasks.undo(notice.id) } end: { if tasks.notice == notice { tasks.notice = nil } }
        }
    }
}

private struct AgendaRow: View {
    let model: AppModel
    let event: CalendarEvent
    @State private var showing = false

    var body: some View {
        TimelineView(.everyMinute) { context in
            let (over, now) = (event.end <= context.date && !event.allDay, !event.allDay && event.start <= context.date && context.date < event.end)
            Button { showing = true } label: {
                HStack(spacing: 12) {
                    Text(event.allDay ? tr("all day") : CalendarRow.time(event.start)).font(.system(size: 13)).monospacedDigit()
                        .foregroundStyle(Color(now ? \.accent : \.secondary)).frame(width: 52, alignment: .leading)
                    Capsule().fill(Color(now ? \.accent : \.ring)).frame(width: 3, height: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.title.isEmpty ? tr("No title") : event.title).font(.system(size: 15)).lineLimit(1)
                        if let place = event.place { Text(place).font(.system(size: 13)).foregroundStyle(Color(\.secondary)).lineLimit(1) }
                    }
                    Spacer()
                }
                .frame(minHeight: 44).opacity(over ? 0.5 : 1).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showing) { EventDetails(model: model, event: event) { showing = false } }
        }
        .overlay(alignment: .top) { Color(\.line).frame(height: 1) }
    }
}

private struct TaskRow: View {
    let row: TodayTasks.Row
    let today: String
    let toggle: () -> Void
    let move: (String) -> Void
    let open: () -> Void
    @State private var picking = false
    @State private var picked = Date.now

    private var task: Checkbox { row.item.task }
    private var done: Bool { row.finished != nil }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: toggle) { Tick(done: done).frame(width: 34, height: 34).contentShape(Rectangle()) }
                .buttonStyle(.plain).padding(.leading, -8)
                .accessibilityLabel(task.text).accessibilityValue(done ? tr("Completed") : tr("Open task")).accessibilityAddTraits(.isToggle)
            Button(action: open) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(task.text).font(.system(size: 15.5)).multilineTextAlignment(.leading)
                        Text(row.item.title).font(.system(size: 13)).foregroundStyle(Color(\.secondary))
                    }
                    Spacer()
                    if let rule = task.repeats {
                        Image(systemName: "repeat").font(.system(size: 11)).foregroundStyle(Color(\.secondary)).help(rule).accessibilityLabel(tr("Repeats: \(rule)"))
                    }
                    Text(when).font(.system(size: 13)).foregroundStyle(Color(\.accent)).monospacedDigit()
                }
                .padding(.vertical, 8).frame(minHeight: 54).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(tr("Open note"))
        }
        .opacity(done ? 0.45 : 1)
        .animation(.easeOut(duration: 0.18), value: done)
        .overlay(alignment: .top) { Color(\.line).frame(height: 1) }
        .contextMenu {
            if !done {
                Section(tr("Move to")) {
                    if task.due != today { Button(tr("Today")) { move(today) } }
                    Button(tr("Tomorrow")) { move(Day.iso(adding: 1)) }
                    Button(tr("Next week")) { move(Day.nextMonday()) }
                    Button(tr("Pick a date…")) { picked = .now; picking = true }
                }
            }
            Button(tr("Open note"), action: open)
        }
        .popover(isPresented: $picking) {
            VStack(alignment: .trailing, spacing: 12) {
                DatePicker(tr("Date"), selection: $picked, displayedComponents: .date).datePickerStyle(.graphical).labelsHidden()
                Button(tr("Move")) { picking = false; move(Day.iso(picked)) }.buttonStyle(MainButton()).keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
    }

    private var when: String {
        guard let due = task.due, due != today else { return task.time ?? "" }
        return Day.label(due, time: task.time)
    }
}

/// The checkbox of the editor, with a tick that draws itself.
private struct Tick: View {
    let done: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Mark: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.minX + 4.8, y: rect.midY + 0.3))
                path.addLine(to: CGPoint(x: rect.minX + 7.5, y: rect.midY + 3))
                path.addLine(to: CGPoint(x: rect.maxX - 4.6, y: rect.midY - 3))
            }
        }
    }

    var body: some View {
        ZStack {
            Circle().inset(by: 0.75).stroke(Color(\.ring), lineWidth: 1.5)
            Circle().fill(Color(\.secondary)).opacity(done ? 1 : 0)
            Mark().trim(from: 0, to: done || reduceMotion ? 1 : 0).stroke(Color(\.content), style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                .opacity(done ? 1 : 0)
        }
        .frame(width: 17, height: 17)
        .animation(.easeOut(duration: 0.2), value: done)
    }
}

/// One line of text that becomes a task in `Tasks.md`, with what Noter understood shown before saving.
private struct QuickAdd: View {
    let model: AppModel
    let today: String
    @State private var text = ""
    @State private var saving = false

    var body: some View {
        let task = QuickTask.read(text, today: today)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "plus").font(.system(size: 13)).foregroundStyle(Color(\.secondary)).frame(width: 17)
                TextField("", text: $text, prompt: Text(tr("Add a task, for example: Send offer tomorrow 15:00")).foregroundStyle(Color(\.secondary).opacity(0.8)))
                    .textFieldStyle(.plain).font(.system(size: 15)).accessibilityLabel(tr("Add a task"))
                    .onSubmit { if let task { save(task) } }
                    .onExitCommand { text = "" }
            }
            .padding(.horizontal, 14).frame(height: 44).background(Color(\.block), in: RoundedRectangle(cornerRadius: 12))
            if let task { QuickPreview(task: task) }
        }
    }

    private func save(_ task: QuickTask) {
        guard !saving else { return }
        saving = true
        let typed = text
        Task {
            // The text stays when saving failed, and when the user is already writing the next task.
            if await model.add(task), text == typed { text = "" }
            saving = false
        }
    }
}

struct QuickPreview: View {
    let task: QuickTask

    var body: some View {
        HStack(spacing: 8) {
            Text(Day.label(task.due, time: task.time)).foregroundStyle(Color(\.accent)).monospacedDigit().fixedSize()
            Text(task.text).lineLimit(1)
            Spacer()
            Text(tr("Return adds it to the note Tasks")).foregroundStyle(Color(\.secondary)).fixedSize()
        }
        .font(.system(size: 13)).padding(.leading, 41).padding(.trailing, 14)
    }
}

struct ReminderProblem: View {
    let problem: Reminders.Problem

    var body: some View {
        HStack(spacing: 12) {
            switch problem {
            case .denied:
                Text(tr("Reminders are blocked. Allow notifications for Noter in System Settings › Notifications."))
                Spacer()
                Button(tr("Open Settings")) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(MainButton(quiet: true)).fixedSize()
            case .failed(let detail): Text(tr("Reminders could not be set: \(detail)"))
            }
        }
        .font(.system(size: 13)).foregroundStyle(Color(\.secondary))
    }
}

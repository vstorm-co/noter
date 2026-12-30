import AppKit
import NoterCore
import SwiftUI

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

struct TodayView: View {
    let model: AppModel
    @State private var tasks: TodayTasks
    @State private var today = Day.iso()
    @State private var events: [CalendarEvent] = []
    @State private var adding: CalendarView.NewEntry?
    @AppStorage("todayView") private var style = Style.list
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Style: String { case list, timeline }
    /// More overdue tasks would push the day off the screen.
    private static let overdueShown = 3

    init(model: AppModel) {
        self.model = model
        _tasks = State(initialValue: TodayTasks(model: model))
    }

    var body: some View {
        Group { if style == .list { list } else { timeline } }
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

    /// The day with its hours, and above it what should have been done before.
    private var timeline: some View {
        let late = model.tasks.filter { ($0.task.due ?? "") < today }
        let items = events.map { CalendarItem.event($0) } + model.tasks.filter { $0.task.due == today }.map { .task($0) }
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 20) {
                header
                QuickAdd(model: model, today: today)
                if let problem = model.reminders.problem { ReminderProblem(problem: problem) }
                if model.events.isOn, model.events.denied { EventsProblem() }
                if !late.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(tr("Overdue")).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(\.secondary)).padding(.bottom, 4)
                        ForEach(late.prefix(Self.overdueShown).map { CalendarItem.task($0) }) { row($0, .line) }
                        if late.count > Self.overdueShown {
                            Button(tr("\(late.count - Self.overdueShown) more")) { style = .list }
                                .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Color(\.secondary)).padding(.leading, 6).padding(.top, 2)
                        }
                    }
                }
            }
            .padding(.bottom, 16)
            TimeGrid(span: CalendarSpan(mode: .day, anchor: Day.date(today)), today: today, items: { _ in items }, pick: { _ in }, adding: $adding, model: model, row: row) { id, place in
                guard let task = model.tasks.first(where: { CalendarItem.task($0).id == id }) else { return false }
                let (due, time) = place.schedule(task.task)
                tasks.schedule(task, to: due, at: time)
                return true
            }
            .id(today)
        }
        .frame(maxWidth: 580).padding(.horizontal, 44).padding(.top, 60).frame(maxWidth: .infinity)
    }

    private func row(_ item: CalendarItem, _ style: CalendarRow.Style) -> CalendarRow {
        CalendarRow(model: model, item: item, style: style) { tasks.complete($0) }
    }

    private var list: some View {
        let rows = tasks.rows
        return ScrollView {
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
            Choice(label: tr("View"), value: $style, options: [(.list, tr("List")), (.timeline, tr("Timeline"))])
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

struct TaskRow: View {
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
            if let task { QuickPreview(task: task, reminds: model.reminders.isOn) }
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
    /// Noter will tell about a task with an hour.
    let reminds: Bool
    @State private var rung = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            if reminds, task.time != nil {
                Image(systemName: "bell.fill").font(.system(size: 11)).foregroundStyle(Color(\.accent)).symbolEffect(.bounce, value: rung)
                    .onAppear { if !reduceMotion { rung += 1 } }
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.4).combined(with: .opacity)).accessibilityLabel(tr("Noter will remind you"))
            }
            Text(Day.label(task.due, time: task.time)).foregroundStyle(Color(\.accent)).monospacedDigit().fixedSize()
            Text(task.text).lineLimit(1)
            Spacer()
            Text(tr("Return adds it to the note Tasks")).foregroundStyle(Color(\.secondary)).fixedSize()
        }
        .font(.system(size: 13)).padding(.leading, 41).padding(.trailing, 14)
        .animation(.snappy(duration: 0.22), value: task.time)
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

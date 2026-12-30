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

/// Tasks and events of one day or of a week, day by day.
struct TodayView: View {
    let model: AppModel
    @State private var tasks: TodayTasks
    @State private var today = Day.iso()
    @State private var anchor = Date.now
    @State private var forward = true
    @State private var events: [CalendarEvent] = []
    @AppStorage("todayMode") private var mode = CalendarMode.day
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.windowButtons) private var windowButtons

    init(model: AppModel) {
        self.model = model
        _tasks = State(initialValue: TodayTasks(model: model))
    }

    private struct Key: Equatable {
        let range: DateInterval
        let events: Int
        let notes: [Int64]
    }

    private var span: CalendarSpan { CalendarSpan(mode: mode, anchor: anchor) }
    private var isNow: Bool { span.range == CalendarSpan(mode: mode, anchor: Day.date(today)).range }
    private var smooth: Animation { reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.28) }

    var body: some View {
        VStack(spacing: 0) {
            bar
            ZStack {
                page.id(span.range).transition(reduceMotion ? .opacity : .push(from: forward ? .trailing : .leading))
            }
            .frame(maxHeight: .infinity).clipped()
        }
        .onSwipe(go)
        .background(PaneBackground(color: \.content, from: .window))
        .overlay(alignment: .bottom) { if model.message == nil { undoBar } }
        .task(id: Key(range: span.range, events: model.events.revision, notes: model.notes.map(\.modifiedMs))) {
            let range = span.range
            await tasks.show(until: Day.iso(range.end, adding: -1))
            let found = await model.events.events(in: range)
            if !Task.isCancelled { withAnimation(smooth) { events = found } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            let wasNow = isNow
            today = Day.iso()
            if wasNow { anchor = .now }
            Task { await model.reload() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // The user may be back from allowing notifications in System Settings.
            if model.reminders.problem != nil { Task { await model.updateReminders() } }
            if model.events.isOn { model.events.refresh() }
        }
    }

    private func go(_ step: Int) { show(span.moved(by: step).anchor) }

    private func show(_ day: Date) {
        forward = day >= anchor
        withAnimation(smooth) { anchor = day }
    }

    // MARK: Header

    private var bar: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            Choice(label: tr("View"), value: Binding(get: { mode }, set: { mode = $0 }), options: [(.day, tr("Day")), (.week, tr("Week"))])
            HStack(spacing: 0) {
                IconButton(symbol: "chevron.left", label: tr("Earlier")) { go(-1) }.keyboardShortcut(.leftArrow, modifiers: .command)
                Button { show(.now) } label: { Text(tr("Today")).font(.system(size: 13, weight: .medium)).padding(.horizontal, 8).frame(height: 34) }
                    .buttonStyle(.icon).disabled(isNow).keyboardShortcut("t", modifiers: .command)
                IconButton(symbol: "chevron.right", label: tr("Later")) { go(1) }.keyboardShortcut(.rightArrow, modifiers: .command)
                Menu {
                    Toggle(tr("Remind me about tasks with a time"), isOn: Binding(get: { model.reminders.isOn }, set: { on in
                        Task {
                            await model.reminders.turn(on: on)
                            await model.updateReminders()
                        }
                    }))
                    Toggle(tr("Show events from my calendars"), isOn: Binding(get: { model.events.isOn }, set: { on in Task { await model.events.turn(on: on) } }))
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 14.5)).frame(width: 34, height: 34)
                }
                .menuStyle(.button).buttonStyle(.icon).menuIndicator(.hidden).fixedSize().help(tr("More")).accessibilityLabel(tr("More"))
            }
            .padding(3).floating()
        }
        .padding(.leading, windowButtons + 8).padding(.trailing, 10).padding(.top, 6).padding(.bottom, 6)
    }

    private var title: String {
        if mode == .week {
            return switch span.range {
            case CalendarSpan(mode: .week, anchor: .now).range: tr("This week")
            case CalendarSpan(mode: .week, anchor: .now).moved(by: 1).range: tr("Next week")
            case CalendarSpan(mode: .week, anchor: .now).moved(by: -1).range: tr("Last week")
            default: tr("Week")
            }
        }
        return switch Day.iso(anchor) {
        case today: tr("Today")
        case Day.iso(Day.date(today), adding: 1): tr("Tomorrow")
        case Day.iso(Day.date(today), adding: -1): tr("Yesterday")
        default: anchor.formatted(.dateTime.weekday(.wide).locale(Language.current.locale)).capitalizedFirst
        }
    }

    private var date: String {
        let style = Date.FormatStyle.dateTime.locale(Language.current.locale)
        guard mode == .week, let (first, last) = span.days.first.flatMap({ first in span.days.last.map { (first, $0) } }), first < last else {
            return anchor.formatted(style.weekday(.wide).day().month(.wide))
        }
        return (first..<last).formatted(Date.IntervalFormatStyle(locale: Language.current.locale).day().month(.wide))
    }

    // MARK: Days

    private var page: some View {
        let (rows, days) = (tasks.rows, span.days.map { (day: $0, iso: Day.iso($0)) })
        return ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 30, weight: .bold)).tracking(-0.6)
                    Text(date).font(.system(size: 15)).foregroundStyle(Color(\.secondary))
                }
                // A new task belongs to the day on the screen, but never to one that is over.
                QuickAdd(model: model, today: today, day: mode == .day ? max(Day.iso(anchor), today) : today)
                if let problem = model.reminders.problem { ReminderProblem(problem: problem) }
                if model.events.isOn, model.events.denied { EventsProblem() }
                // In a week the late tasks of its own days stand under those days.
                let since = mode == .week ? Day.iso(span.range.start) : today
                if isNow { group(tr("Overdue"), rows.filter { ($0.item.task.due ?? "") < since }) }
                if mode == .week {
                    VStack(alignment: .leading, spacing: 18) { ForEach(days, id: \.iso) { weekday($0.day, $0.iso, rows) } }
                } else {
                    let iso = Day.iso(anchor)
                    let (own, next) = (rows.filter { $0.item.task.due == iso }, isNow ? rows.filter { ($0.item.task.due ?? "") > today } : [])
                    agenda
                    group(isNow ? tr("Today") : tr("Tasks"), own, day: iso)
                    group(tr("Next 7 days"), next)
                    if own.isEmpty, next.isEmpty, events.isEmpty, !isNow || !rows.contains(where: { ($0.item.task.due ?? "") < today }) {
                        EmptyState(symbol: "sun.max", title: isNow ? tr("Nothing is due in the next 7 days") : tr("Nothing planned"), detail: tr("Add a task above, or a date next to a checkbox in a note.")).padding(.top, 60)
                    }
                }
            }
            .animation(smooth, value: rows.map(\.id))
            .frame(maxWidth: 580, alignment: .leading).padding(.horizontal, 44).padding(.top, 14).padding(.bottom, 90).frame(maxWidth: .infinity)
        }
    }

    /// What is in the calendars of the Mac. Finished meetings stay, only quieter.
    @ViewBuilder private var agenda: some View {
        if !events.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                heading(tr("Calendar"))
                ForEach(events) { AgendaRow(model: model, event: $0) }
            }
        }
    }

    private func weekday(_ day: Date, _ iso: String, _ rows: [TodayTasks.Row]) -> some View {
        let (interval, own) = (span.interval(day), rows.filter { $0.item.task.due == iso })
        let here = events.filter { $0.isOn(interval) }
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                forward = true
                withAnimation(smooth) { (anchor, mode) = (day, .day) }
            } label: {
                HStack(spacing: 8) {
                    Text(day.formatted(.dateTime.weekday(.wide).locale(Language.current.locale)).capitalizedFirst).font(.system(size: 15, weight: .semibold))
                    Text(day.formatted(.dateTime.day().month(.wide).locale(Language.current.locale))).font(.system(size: 13)).foregroundStyle(Color(\.secondary))
                    if iso == today { Text(tr("Today")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color(\.accent)).padding(.horizontal, 8).frame(height: 20).background(Color(\.added), in: Capsule()) }
                    Spacer(minLength: 0)
                    if own.isEmpty, here.isEmpty { Text(tr("Free")).font(.system(size: 13)).foregroundStyle(Color(\.secondary)) }
                }
                .frame(height: 34).contentShape(Rectangle())
            }
            .buttonStyle(.press).help(tr("Show this day"))
            ForEach(here) { AgendaRow(model: model, event: $0) }
            ForEach(own) { taskRow($0, day: iso) }
        }
        .opacity(iso < today ? 0.6 : 1)
        .modifier(DayDrop { ids in
            guard let row = tasks.rows.first(where: { ids.first == CalendarItem.task($0.item).id }), row.item.task.due != iso else { return false }
            tasks.move(row.item, to: iso)
            return true
        })
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(\.secondary)).padding(.bottom, 8).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func group(_ title: String, _ rows: [TodayTasks.Row], day: String? = nil) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                heading(title)
                ForEach(rows) { taskRow($0, day: day) }
            }
        }
    }

    private func taskRow(_ row: TodayTasks.Row, day: String?) -> some View {
        TaskRow(row: row, today: today, day: day, toggle: { tasks.toggle(row) }, move: { tasks.move(row.item, to: $0) }, open: { Task { await model.open(row.item) } })
            .draggable(CalendarItem.task(row.item).id).transition(.opacity)
    }

    @ViewBuilder private var undoBar: some View {
        if let notice = tasks.notice {
            UndoBar(text: notice.text, id: notice.id) { tasks.undo(notice.id) } end: { if tasks.notice == notice { tasks.notice = nil } }
        }
    }
}

/// A task dropped on a day moves to it.
private struct DayDrop: ViewModifier {
    let onDrop: ([String]) -> Bool
    @State private var over = false

    func body(content: Content) -> some View {
        content.contentShape(Rectangle())
            .background(Color(\.accent).opacity(over ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 10).inset(by: -8))
            .animation(.easeOut(duration: 0.12), value: over)
            .dropDestination(for: String.self) { ids, _ in onDrop(ids) } isTargeted: { over = $0 }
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
            .buttonStyle(.press)
            .popover(isPresented: $showing) { EventDetails(model: model, event: event) { showing = false } }
        }
        .overlay(alignment: .top) { Color(\.line).frame(height: 1) }
    }
}

struct TaskRow: View {
    let row: TodayTasks.Row
    let today: String
    /// Written above the row, so the row does not repeat it.
    var day: String?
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
                .buttonStyle(.press).padding(.leading, -8)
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
            .buttonStyle(.press).help(tr("Open note"))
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
        guard let due = task.due, due != day ?? today else { return task.time ?? "" }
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
    /// Where a task without a date goes.
    let day: String
    @State private var text = ""
    @State private var saving = false

    var body: some View {
        let task = QuickTask.read(text, today: today, day: day)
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

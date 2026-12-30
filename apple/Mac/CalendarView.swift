import NoterCore
import SwiftUI

/// Tasks with a date and the events of the Mac on one page: a day, a week or a month.
struct CalendarView: View {
    static let hour = 52.0
    static let gutter = 54.0

    let model: AppModel
    @AppStorage("calendarMode") private var mode = CalendarMode.week
    @State private var anchor = Date.now
    @State private var today = Day.iso()
    @State private var events: [CalendarEvent] = []
    @State private var tasks: [DatedTask] = []
    @State private var adding: NewEntry?
    @State private var done: (change: TaskChange, text: String, id: UUID)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.windowButtons) private var windowButtons

    struct NewEntry: Equatable {
        let day: Date
        var time: String?
        /// Opened with the button, not by clicking a day.
        var fromButton = false
    }

    private struct Key: Equatable {
        let range: DateInterval
        let events: Int
        let notes: [Int64]
        let today: String
    }

    private var span: CalendarSpan { CalendarSpan(mode: mode, anchor: anchor) }

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.events.isOn, model.events.denied { EventsProblem().padding(.horizontal, 24).padding(.bottom, 12) }
            Group {
                if mode == .month {
                    MonthGrid(span: span, today: today, items: items, pick: { anchor = $0; mode = .day }, adding: $adding, model: model, row: row, move: move)
                } else {
                    TimeGrid(span: span, today: today, items: items, pick: { anchor = $0; mode = .day }, adding: $adding, model: model, row: row, move: move)
                }
            }
            .id(span.range).transition(.asymmetric(insertion: .opacity, removal: .identity))
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: span.range)
        .background(PaneBackground(color: \.content, from: .window))
        .overlay(alignment: .bottom) {
            if let done, model.message == nil {
                UndoBar(text: done.text, id: done.id) { undo() } end: { if self.done?.id == done.id { self.done = nil } }
            }
        }
        .task(id: Key(range: span.range, events: model.events.revision, notes: model.notes.map(\.modifiedMs), today: today)) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in today = Day.iso() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 22, weight: .bold)).tracking(-0.4).lineLimit(1).contentTransition(.opacity)
            Spacer(minLength: 12)
            Choice(label: tr("View"), value: $mode, options: [(.day, tr("Day")), (.week, tr("Week")), (.month, tr("Month"))])
            HStack(spacing: 0) {
                IconButton(symbol: "chevron.left", label: tr("Earlier")) { anchor = span.moved(by: -1).anchor }.keyboardShortcut(.leftArrow, modifiers: .command)
                Button { anchor = .now } label: { Text(tr("Today")).font(.system(size: 13, weight: .medium)).padding(.horizontal, 8).frame(height: 34).contentShape(Rectangle()) }
                    .buttonStyle(.plain).keyboardShortcut("t", modifiers: .command)
                IconButton(symbol: "chevron.right", label: tr("Later")) { anchor = span.moved(by: 1).anchor }.keyboardShortcut(.rightArrow, modifiers: .command)
                IconButton(symbol: "plus", label: tr("Add a task")) { adding = NewEntry(day: mode == .day ? anchor : .now, fromButton: true) }
                    .newTask($adding, model: model, edge: .bottom) { $0.fromButton }
            }
            .padding(3).floating()
        }
        .padding(.leading, max(24, windowButtons + 8)).padding(.trailing, 16).padding(.top, 12).padding(.bottom, 14)
    }

    private var title: String {
        let style = Date.FormatStyle.dateTime.locale(Language.current.locale)
        return switch mode {
        case .day: anchor.formatted(style.weekday(.wide).day().month(.wide))
        case .week, .month: anchor.formatted(style.month(.wide).year()).capitalizedFirst
        }
    }

    // MARK: What is on a day

    private func items(_ day: Date) -> [CalendarItem] {
        let (iso, interval) = (Day.iso(day), span.interval(day))
        return events.filter { $0.isOn(interval) }.map { .event($0) } + tasks.filter { $0.task.due == iso }.map { .task($0) }
    }

    private func row(_ item: CalendarItem, _ style: CalendarRow.Style) -> CalendarRow {
        CalendarRow(model: model, item: item, style: style) { task in
            Task { if let change = await model.complete(task) { done = (change, tr("Completed: \(task.task.text)"), UUID()) } }
        }
    }

    private func move(_ id: String, to day: Date) -> Bool {
        guard let task = tasks.first(where: { CalendarItem.task($0).id == id }), task.task.due != Day.iso(day) else { return false }
        Task { if let change = await model.move(task, to: Day.iso(day)) { done = (change, "\(task.task.text) · \(Day.label(Day.iso(day)))", UUID()) } }
        return true
    }

    private func undo() {
        guard let change = done?.change else { return }
        done = nil
        Task { _ = await model.undo(change) }
    }

    private func load() async {
        let range = span.range
        let (first, last) = (Day.iso(range.start), Day.iso(range.end, adding: -1))
        if let found = await model.attempt({ try $0.datedTasks(until: last) }) { tasks = found.filter { ($0.task.due ?? "") >= first } }
        let found = await model.events.events(in: range)
        if !Task.isCancelled { events = found }
    }
}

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

/// An event or a task, as a line or as a block of time.
struct CalendarRow: View {
    enum Style { case line, block }

    let model: AppModel
    let item: CalendarItem
    let style: Style
    let complete: (DatedTask) -> Void
    @State private var showing = false
    @State private var hovered = false

    var body: some View {
        switch item {
        case .event(let event):
            Button { showing = true } label: { label(event.title.isEmpty ? tr("No title") : event.title, time: event.allDay ? nil : Self.time(event.start)) { bar } }
                .buttonStyle(.plain)
                .popover(isPresented: $showing, arrowEdge: .trailing) { EventDetails(model: model, event: event) { showing = false } }
        case .task(let task):
            Button { Task { await model.show(task.path) } } label: {
                label(task.task.text, time: task.task.time) {
                    Button { complete(task) } label: { Image(systemName: "circle").font(.system(size: 11)).foregroundStyle(Color(\.accent)).frame(width: 14, height: 16).contentShape(Rectangle()) }
                        .buttonStyle(.plain).accessibilityLabel(tr("Mark as done"))
                }
            }
            .buttonStyle(.plain).help(task.title).draggable(item.id)
        }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 6, style: .continuous) }
    private var isTask: Bool { if case .task = item { true } else { false } }
    private var bar: some View { Capsule().fill(Color(\.ring)).frame(width: 3).padding(.vertical, 1).frame(maxHeight: style == .line ? 14 : .infinity) }

    private func label(_ title: String, time: String?, @ViewBuilder mark: () -> some View) -> some View {
        HStack(alignment: style == .line ? .center : .top, spacing: 6) {
            mark()
            if style == .line {
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
                if let time { Text(time).foregroundStyle(Color(\.secondary)).monospacedDigit().layoutPriority(1) }
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    // A narrow block breaks lines between words only, so a long word is cut instead.
                    ViewThatFits(in: .horizontal) {
                        Text(title).lineLimit(1).fixedSize()
                        Text(title).lineLimit(title.contains(" ") ? 3 : 1).allowsTightening(true)
                    }
                    .font(.system(size: 12, weight: .medium))
                    if let time { Text(time).font(.system(size: 11)).foregroundStyle(Color(\.secondary)).monospacedDigit().lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 6).padding(.vertical, 3)
        .frame(maxWidth: .infinity, maxHeight: style == .block ? .infinity : nil, alignment: .topLeading)
        .background(isTask ? Color(\.added) : Color(\.selection).opacity(hovered ? 1 : 0.75), in: shape)
        // The lines of the hours would show through.
        .background(Color(\.content), in: shape)
        .clipped().contentShape(Rectangle()).onHover { hovered = $0 }
    }

    static func time(_ date: Date) -> String { date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Language.current.locale)) }
}

/// A day or a week with hours down the page.
private struct TimeGrid: View {
    let span: CalendarSpan
    let today: String
    let items: (Date) -> [CalendarItem]
    let pick: (Date) -> Void
    @Binding var adding: CalendarView.NewEntry?
    let model: AppModel
    let row: (CalendarItem, CalendarRow.Style) -> CalendarRow
    let move: (String, Date) -> Bool

    var body: some View {
        let days = span.days.map { (day: $0, items: items($0)) }
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                Color.clear.frame(width: CalendarView.gutter, height: 1)
                ForEach(days, id: \.day) { day, items in
                    VStack(spacing: 6) {
                        if span.mode == .week { DayName(day: day, isToday: Day.iso(day) == today) { pick(day) } }
                        VStack(spacing: 3) { ForEach(items.filter(\.isAllDay)) { row($0, .line) } }
                    }
                    .padding(.horizontal, 3).padding(.bottom, 8).frame(maxWidth: .infinity, alignment: .top)
                    .contentShape(Rectangle()).dropDestination(for: String.self) { ids, _ in ids.first.map { move($0, day) } ?? false }
                }
            }
            .padding(.trailing, 14)
            Color(\.line).frame(height: 1)
            ScrollViewReader { scroller in
                ScrollView {
                    HStack(alignment: .top, spacing: 0) {
                        hours
                        ForEach(days, id: \.day) { day, items in
                            DayColumn(day: span.interval(day), isToday: Day.iso(day) == today, items: items.filter { !$0.isAllDay }, adding: $adding, model: model, row: row)
                                .dropDestination(for: String.self) { ids, _ in ids.first.map { move($0, day) } ?? false }
                        }
                    }
                    .padding(.trailing, 14).padding(.vertical, 10)
                }
                .onAppear {
                    let hour = span.days.contains { Day.iso($0) == today } ? Calendar.current.component(.hour, from: .now) - 2 : 7
                    scroller.scrollTo(min(max(hour, 0), 23), anchor: UnitPoint(x: 0, y: 0.02))
                }
            }
        }
    }

    private var hours: some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { hour in
                Text(String(format: "%d:00", hour)).font(.system(size: 11)).monospacedDigit().foregroundStyle(Color(\.secondary))
                    .frame(width: CalendarView.gutter - 10, height: CalendarView.hour, alignment: .topTrailing).offset(y: -7).padding(.trailing, 10).id(hour)
            }
        }
    }
}

private struct DayColumn: View {
    let day: DateInterval
    let isToday: Bool
    let items: [CalendarItem]
    @Binding var adding: CalendarView.NewEntry?
    let model: AppModel
    let row: (CalendarItem, CalendarRow.Style) -> CalendarRow

    var body: some View {
        let slots = DayLayout.slots(items.map { $0.minutes(in: day) })
        GeometryReader { area in
            ZStack(alignment: .topLeading) {
                ForEach(0..<24, id: \.self) { hour in
                    Color(\.line).opacity(0.8).frame(height: 1).offset(y: Double(hour) * CalendarView.hour)
                }
                ForEach(Array(zip(items, slots)), id: \.0.id) { item, slot in
                    let width = (area.size.width - 6) / Double(slot.lanes)
                    row(item, .block)
                        .frame(width: max(width - 2, 1), height: (slot.end - slot.start) / 60 * CalendarView.hour - 2)
                        .offset(x: 3 + Double(slot.lane) * width, y: slot.start / 60 * CalendarView.hour + 1)
                }
                if let adding, isHere(adding), let start = CalendarItem.minutes(adding.time) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(\.accent).opacity(0.18))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color(\.accent), lineWidth: 1))
                        .newTask($adding, model: model, edge: .trailing, when: isHere)
                        .frame(width: max(area.size.width - 6, 1), height: CalendarView.hour / 2 - 2).offset(x: 3, y: start / 60 * CalendarView.hour + 1)
                }
                if isToday {
                    TimelineView(.everyMinute) { context in
                        HStack(spacing: 0) {
                            Circle().fill(.red).frame(width: 7, height: 7)
                            Color.red.frame(height: 1.5)
                        }
                        .offset(x: -3.5, y: context.date.timeIntervalSince(day.start) / 3600 * CalendarView.hour - 3.5)
                    }
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
        }
        .frame(maxWidth: .infinity).frame(height: 24 * CalendarView.hour)
        .overlay(alignment: .leading) { Color(\.line).frame(width: 1) }
        .contentShape(Rectangle())
        .onTapGesture(count: 2, coordinateSpace: .local) { place in
            let half = Int(max(place.y, 0) / CalendarView.hour * 2)
            adding = CalendarView.NewEntry(day: day.start, time: String(format: "%02d:%02d", min(half / 2, 23), half % 2 * 30))
        }
    }

    private func isHere(_ entry: CalendarView.NewEntry) -> Bool { !entry.fromButton && entry.day == day.start }
}

private struct DayName: View {
    let day: Date
    let isToday: Bool
    let pick: () -> Void

    var body: some View {
        let style = Date.FormatStyle.dateTime.locale(Language.current.locale)
        Button(action: pick) {
            HStack(spacing: 5) {
                Text(day.formatted(style.weekday(.abbreviated))).foregroundStyle(Color(\.secondary))
                Text(day.formatted(style.day())).fontWeight(.semibold).foregroundStyle(Color(isToday ? \.content : \.text))
                    .frame(minWidth: 24, minHeight: 24).background { if isToday { Circle().fill(Color(\.accent)) } }
            }
            .font(.system(size: 13)).monospacedDigit().frame(height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct MonthGrid: View {
    let span: CalendarSpan
    let today: String
    let items: (Date) -> [CalendarItem]
    let pick: (Date) -> Void
    @Binding var adding: CalendarView.NewEntry?
    let model: AppModel
    let row: (CalendarItem, CalendarRow.Style) -> CalendarRow
    let move: (String, Date) -> Bool

    var body: some View {
        let (days, style) = (span.days, Date.FormatStyle.dateTime.locale(Language.current.locale))
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(days.prefix(7), id: \.self) { Text($0.formatted(style.weekday(.abbreviated))).font(.system(size: 12)).foregroundStyle(Color(\.secondary)).frame(maxWidth: .infinity) }
            }
            .padding(.bottom, 8)
            ForEach(0..<6, id: \.self) { week in
                HStack(spacing: 0) { ForEach(days[week * 7..<week * 7 + 7], id: \.self) { cell($0) } }
                    .overlay(alignment: .top) { Color(\.line).frame(height: 1) }
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 14)
    }

    private func cell(_ day: Date) -> some View {
        let (items, isToday) = (items(day), Day.iso(day) == today)
        let inMonth = span.calendar.isDate(day, equalTo: span.anchor, toGranularity: .month)
        return GeometryReader { area in
            // As many rows as fit; the last one says how many are left.
            let room = max(Int((area.size.height - 34) / 23), 0)
            let shown = items.count > room ? max(room - 1, 0) : items.count
            VStack(alignment: .leading, spacing: 3) {
                Button { pick(day) } label: {
                    Text(day.formatted(.dateTime.day())).font(.system(size: 12.5, weight: isToday ? .semibold : .regular)).monospacedDigit()
                        .foregroundStyle(Color(isToday ? \.content : inMonth ? \.text : \.ring))
                        .frame(width: 24, height: 24).background { if isToday { Circle().fill(Color(\.accent)) } }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                ForEach(items.prefix(shown)) { row($0, .line).frame(height: 20) }
                if shown < items.count {
                    Button(tr("\(items.count - shown) more")) { pick(day) }.buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(Color(\.secondary)).padding(.leading, 6)
                }
            }
            .padding(4).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .opacity(inMonth ? 1 : 0.6).clipped().contentShape(Rectangle())
        .overlay(alignment: .leading) { Color(\.line).frame(width: 1) }
        .onTapGesture(count: 2) { adding = CalendarView.NewEntry(day: day) }
        .newTask($adding, model: model, edge: .trailing) { !$0.fromButton && $0.day == day }
        .dropDestination(for: String.self) { ids, _ in ids.first.map { move($0, day) } ?? false }
    }
}

private extension View {
    /// The small form opens at the place that was clicked.
    func newTask(_ entry: Binding<CalendarView.NewEntry?>, model: AppModel, edge: Edge, when isHere: @escaping (CalendarView.NewEntry) -> Bool) -> some View {
        popover(isPresented: Binding(get: { entry.wrappedValue.map(isHere) ?? false }, set: { if !$0 { entry.wrappedValue = nil } }), arrowEdge: edge) {
            if let value = entry.wrappedValue { NewTask(model: model, entry: value) { entry.wrappedValue = nil } }
        }
    }
}

private struct NewTask: View {
    let model: AppModel
    let entry: CalendarView.NewEntry
    let onDone: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        // "tomorrow 15:00" in the text wins over the place that was clicked.
        let day = Day.iso(entry.day)
        let task = QuickTask.read(text, today: Day.iso(), day: day, time: entry.time)
        VStack(alignment: .leading, spacing: 10) {
            TextField(tr("Add a task"), text: $text).textFieldStyle(.plain).font(.system(size: 14.5)).focused($focused)
                .onSubmit { save(task) }.onExitCommand(perform: onDone)
            HStack {
                Text(Day.label(task?.due ?? day, time: task == nil ? entry.time : task?.time)).font(.system(size: 13)).foregroundStyle(Color(\.accent)).monospacedDigit()
                Spacer()
                Button(tr("Add")) { save(task) }.buttonStyle(MainButton()).disabled(task == nil)
            }
        }
        .padding(16).frame(width: 300).onAppear { focused = true }
    }

    private func save(_ task: QuickTask?) {
        guard let task else { return }
        Task { if await model.add(task) { onDone() } }
    }
}

struct EventDetails: View {
    let model: AppModel
    let event: CalendarEvent
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(event.title.isEmpty ? tr("No title") : event.title).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            line("clock", event.when)
            if let place = event.place { line("mappin", place) }
            if !event.people.isEmpty { line("person.2", event.people.formatted(.list(type: .and).locale(Language.current.locale))) }
            line("calendar", event.calendar)
            Button(model.meetingNote(for: event) == nil ? tr("Create a meeting note") : tr("Open the meeting note")) {
                onDone()
                Task { await model.openMeetingNote(for: event) }
            }
            .buttonStyle(MainButton()).padding(.top, 4)
            if !model.recorder.isActive {
                Button(tr("Record")) {
                    onDone()
                    Task {
                        await model.openMeetingNote(for: event)
                        if let note = model.meetingNote(for: event) { await model.record(in: note) }
                    }
                }
                .buttonStyle(MainButton(quiet: true))
            }
        }
        .padding(18).frame(width: 300, alignment: .leading)
    }

    private func line(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).font(.system(size: 11.5)).frame(width: 16)
            Text(text).fixedSize(horizontal: false, vertical: true).lineLimit(6).textSelection(.enabled)
        }
        .font(.system(size: 13)).foregroundStyle(Color(\.secondary))
    }
}

struct EventsProblem: View {
    var body: some View {
        HStack(spacing: 12) {
            Text(tr("Noter cannot see your calendars. Allow it in System Settings › Privacy & Security › Calendars."))
            Spacer()
            Button(tr("Open Settings")) {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") { NSWorkspace.shared.open(url) }
            }
            .buttonStyle(MainButton(quiet: true)).fixedSize()
        }
        .font(.system(size: 13)).foregroundStyle(Color(\.secondary))
    }
}

struct UndoBar: View {
    let text: String
    let id: UUID
    let undo: () -> Void
    let end: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(text).font(.system(size: 13)).lineLimit(1)
            Button(tr("Undo"), action: undo)
                .buttonStyle(.plain).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(\.accent)).frame(height: 34).contentShape(Rectangle())
        }
        .padding(.horizontal, 18).padding(.vertical, 3)
        .floating().frame(maxWidth: 480).padding(.bottom, 24).transition(.opacity)
        .task(id: id) {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { end() }
        }
    }
}

extension String {
    /// Month names are lowercase in Polish, also at the start of a title.
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

// MARK: Meeting notes

extension CalendarEvent {
    /// "Wed, 30 Dec, 15:00–16:00".
    var when: String {
        let style = Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(Language.current.locale)
        if allDay { return start.formatted(style) }
        return "\(start.formatted(style)), \(CalendarRow.time(start))–\(CalendarRow.time(end))"
    }

    var noteTitle: String { "\(title.isEmpty ? tr("Meeting") : title) \(Day.iso(start))" }

    /// What a meeting note begins with, below the template of its folder.
    var noteText: String {
        var lines = [([when, place].compactMap(\.self)).joined(separator: " · "), ""]
        if !people.isEmpty { lines += ["**\(tr("People")):** " + people.joined(separator: ", "), ""] }
        return lines.joined(separator: "\n") + "\n" + Self.emptyMeeting
    }

    static var emptyMeeting: String { "## \(tr("Notes"))\n\n\n## \(tr("Next steps"))\n\n- [ ] \n" }
}

extension AppModel {
    private static func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// The name of a file cannot hold every character of a title, so only letters and digits are compared.
    func meetingNote(for event: CalendarEvent) -> String? {
        let wanted = Self.plain(event.noteTitle)
        return allNotes.first { Self.plain($0.title) == wanted }?.path
    }

    func openMeetingNote(for event: CalendarEvent) async {
        if let path = meetingNote(for: event) { return await show(path) }
        guard let path = await newNote(in: tr("Meetings"), title: event.noteTitle, text: event.noteText) else { return }
        await show(path)
        editor.focus()
    }

    /// Writes a note without opening it. The text comes after the template of the folder.
    func newNote(in folder: String, title: String, text: String) async -> String? {
        let standard = Self.addsStandardProperties
        let path = await attempt { core in
            let path = try core.createNote(folder: folder, title: title, start: .ofFolder, standard: standard)
            let base = try core.read(path: path)
            _ = try core.save(path: path, base: base, text: base + text)
            return path
        }
        await reload()
        return path
    }
}

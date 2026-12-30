import NoterCore
import SwiftUI

/// Tasks with a date and the events of the iPhone: a day, a week or a month.
struct CalendarScreen: View {
    let model: PhoneModel
    @AppStorage("calendarMode") private var mode = CalendarMode.month
    /// The chosen day; the week and the month are the ones around it.
    @State private var anchor = Date.now
    @State private var today = Day.iso()
    @State private var events: [CalendarEvent] = []
    @State private var tasks: [DatedTask] = []
    @State private var entry: NewEntry?
    @State private var shownEvent: CalendarEvent?
    @State private var moving: DatedTask?
    @State private var done: Done?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    struct NewEntry: Identifiable {
        let id = UUID()
        let day: Date
        var time: String?
    }

    private struct Done: Equatable {
        let id = UUID()
        let change: TaskChange
        let text: String
    }

    private struct Key: Equatable {
        let range: DateInterval
        let events: Int
        let notes: [Int64]
        let today: String
    }

    private var span: CalendarSpan { CalendarSpan(mode: mode, anchor: anchor) }
    /// A day has the rest of its week above it.
    private var loaded: CalendarSpan { CalendarSpan(mode: mode == .day ? .week : mode, anchor: anchor) }

    var body: some View {
        Group {
            switch mode {
            case .day: day
            case .week: HourGrid(span: span, today: today, items: items, pick: { anchor = $0; mode = .day }, add: { entry = $0 }, block: block)
            case .month: month
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) { controls }
        .background { Color(\.content).ignoresSafeArea() }
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: anchor)
        .navigationTitle(title).toolbarTitleDisplayMode(.inlineLarge)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button(tr("Add a task"), systemImage: "plus") { entry = NewEntry(day: anchor) } }
            SettingsButton(model: model)
        }
        .overlay(alignment: .bottom) {
            if model.message == nil, let done {
                Notice(text: done.text, action: (tr("Undo"), undo)) { if self.done == done { self.done = nil } }.id(done.id)
            }
        }
        .task(id: Key(range: loaded.range, events: model.events.revision, notes: model.notes.map(\.modifiedMs), today: today)) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in today = Day.iso() }
        .onChange(of: model.tasks) { today = Day.iso() }
        .sheet(item: $shownEvent) { EventSheet(model: model, event: $0) }
        .sheet(item: $entry) { NewTaskSheet(model: model, entry: $0, today: today) }
        .sheet(isPresented: Binding(get: { moving != nil }, set: { if !$0 { moving = nil } })) {
            if let task = moving { DateSheet(title: task.task.text, start: Day.date(task.task.due)) { move(task, to: $0) } }
        }
    }

    /// The days below say the rest, and a long title would be cut.
    private var title: String {
        let style = Date.FormatStyle.dateTime.locale(Language.current.locale)
        let isThisYear = span.calendar.isDate(anchor, equalTo: .now, toGranularity: .year)
        return switch mode {
        case .day: anchor.formatted(isThisYear ? style.day().month(.wide) : style.day().month(.abbreviated).year())
        case .week, .month: anchor.formatted(isThisYear ? style.month(.wide) : style.month(.abbreviated).year()).capitalizedFirst
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            Picker(tr("View"), selection: $mode) {
                Text(tr("Day")).tag(CalendarMode.day)
                Text(tr("Week")).tag(CalendarMode.week)
                Text(tr("Month")).tag(CalendarMode.month)
            }
            .pickerStyle(.segmented)
            step("chevron.left", tr("Earlier"), -1).padding(.leading, 6)
            Button(tr("Today")) { anchor = .now }.font(.subheadline.weight(.medium)).foregroundStyle(Color(\.accent)).fixedSize().frame(minHeight: 44)
            step("chevron.right", tr("Later"), 1)
        }
        .buttonStyle(.plain).padding(.leading, 16).padding(.trailing, 6).padding(.bottom, 4).background(Color(\.content))
    }

    private func step(_ symbol: String, _ label: String, _ by: Int) -> some View {
        Button { anchor = span.moved(by: by).anchor } label: { Image(systemName: symbol).font(.subheadline.weight(.semibold)).frame(width: 40, height: 44).contentShape(Rectangle()) }
            .accessibilityLabel(label)
    }

    // MARK: Day

    private var day: some View {
        VStack(spacing: 0) {
            WeekStrip(days: loaded.days, chosen: anchor, today: today, items: items) { anchor = $0 }
                .padding(.horizontal, 10).padding(.bottom, 8).turnsPages { anchor = loaded.moved(by: $0).anchor }
            HourGrid(span: span, today: today, items: items, pick: { _ in }, add: { entry = $0 }, block: block)
        }
    }

    // MARK: Month

    private var month: some View {
        let chosen = items(anchor)
        return List {
            VStack(spacing: 2) {
                WeekdayNames(days: Array(span.days.prefix(7)))
                ForEach(0..<6, id: \.self) { week in
                    WeekStrip(days: Array(span.days[week * 7..<week * 7 + 7]), chosen: anchor, today: today, month: anchor, showsNames: false, items: items) { anchor = $0 }
                }
            }
            .turnsPages { anchor = span.moved(by: $0).anchor }
            .listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 8, trailing: 10)).listRowSeparator(.hidden)
            SectionTitle(text: anchor.formatted(.dateTime.locale(Language.current.locale).weekday(.wide).day().month(.wide)).capitalizedFirst)
            ForEach(chosen) { item in
                switch item {
                case .event(let event): AgendaRow(event: event) { shownEvent = event }
                case .task(let task):
                    TaskRow(row: TodayTasks.Row(id: item.id, item: task, finished: nil), today: today, page: Day.iso(anchor), toggle: { complete(task) }, move: { move(task, to: $0) }, pick: { moving = task }, open: { model.push(task.path) })
                }
            }
            if chosen.isEmpty { Text(tr("Nothing on this day")).font(.subheadline).foregroundStyle(Color(\.secondary)).listRow().listRowSeparator(.hidden) }
        }
        .pageList().refreshable { await model.refresh() }
    }

    // MARK: What is on a day

    private func items(_ day: Date) -> [CalendarItem] {
        let (iso, interval) = (Day.iso(day), span.interval(day))
        return events.filter { $0.isOn(interval) }.map { .event($0) } + tasks.filter { $0.task.due == iso }.map { .task($0) }
    }

    private func block(_ item: CalendarItem, _ style: CalendarBlock.Style) -> CalendarBlock {
        CalendarBlock(item: item, style: style) {
            switch item {
            case .event(let event): shownEvent = event
            case .task(let task): model.push(task.path)
            }
        } complete: { complete($0) } pick: { moving = $0 }
    }

    private func complete(_ task: DatedTask) {
        Task { if let change = await model.complete(task) { done = Done(change: change, text: tr("Completed: \(task.task.text)")) } }
    }

    private func move(_ task: DatedTask, to day: String) {
        guard task.task.due != day else { return }
        Task { if let change = await model.move(task, to: day) { done = Done(change: change, text: "\(task.task.text) · \(Day.label(day))") } }
    }

    private func undo() {
        guard let change = done?.change else { return }
        done = nil
        Task { _ = await model.undo(change) }
    }

    private func load() async {
        let range = loaded.range
        let (first, last) = (Day.iso(range.start), Day.iso(range.end, adding: -1))
        if let found = await model.attempt({ try $0.datedTasks(until: last) }) { tasks = found.filter { ($0.task.due ?? "") >= first } }
        let found = await model.events.events(in: range)
        if !Task.isCancelled { events = found }
    }
}

private extension View {
    /// A swipe to the side goes to the next page, as in other calendars.
    func turnsPages(_ turn: @escaping (Int) -> Void) -> some View {
        contentShape(Rectangle()).simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { drag in
            let (across, down) = (drag.translation.width, drag.translation.height)
            if abs(across) > 60, abs(across) > 2 * abs(down) { turn(across < 0 ? 1 : -1) }
        })
    }
}

private struct WeekdayNames: View {
    let days: [Date]
    var body: some View {
        HStack(spacing: 0) {
            ForEach(days, id: \.self) { Text($0.formatted(.dateTime.locale(Language.current.locale).weekday(.abbreviated))).font(.caption).foregroundStyle(Color(\.secondary)).frame(maxWidth: .infinity) }
        }
        .accessibilityHidden(true)
    }
}

/// Seven days to choose from, with a dot for each thing on them.
private struct WeekStrip: View {
    let days: [Date]
    let chosen: Date
    let today: String
    /// Days of other months are lighter.
    var month: Date?
    var showsNames = true
    let items: (Date) -> [CalendarItem]
    let pick: (Date) -> Void

    var body: some View {
        VStack(spacing: 2) {
            if showsNames { WeekdayNames(days: days) }
            HStack(spacing: 0) { ForEach(days, id: \.self) { cell($0) } }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func cell(_ day: Date) -> some View {
        let (items, calendar, isToday) = (items(day), CalendarSpan.system, Day.iso(day) == today)
        let (isChosen, isInside) = (calendar.isDate(day, inSameDayAs: chosen), month.map { calendar.isDate(day, equalTo: $0, toGranularity: .month) } ?? true)
        return Button { pick(day) } label: {
            VStack(spacing: 3) {
                Text(day.formatted(.dateTime.day())).fontWeight(isToday || isChosen ? .semibold : .regular).monospacedDigit()
                    .foregroundStyle(Color(isChosen ? \.content : isToday ? \.accent : isInside ? \.text : \.ring))
                    .frame(width: 34, height: 34).background { if isChosen { Circle().fill(Color(isToday ? \.accent : \.text)) } }
                HStack(spacing: 3) {
                    ForEach(Array(CalendarItem.dots(for: items).enumerated()), id: \.offset) { _, isTask in
                        Circle().fill(Color(isTask ? \.accent : \.ring)).frame(width: 5, height: 5)
                    }
                }
                .frame(height: 5).opacity(isInside ? 1 : 0.5)
            }
            .frame(maxWidth: .infinity, minHeight: 46).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityElement(children: .ignore)
        .accessibilityLabel(day.formatted(.dateTime.locale(Language.current.locale).weekday(.wide).day().month(.wide)))
        .accessibilityValue(tr("Tasks and events: \(items.count)")).accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
    }
}

/// Hours down the page, for one day or for a week.
private struct HourGrid: View {
    static let hour = 54.0
    static let gutter = 46.0

    let span: CalendarSpan
    let today: String
    let items: (Date) -> [CalendarItem]
    let pick: (Date) -> Void
    let add: (CalendarScreen.NewEntry) -> Void
    let block: (CalendarItem, CalendarBlock.Style) -> CalendarBlock

    private var isWeek: Bool { span.mode == .week }

    var body: some View {
        let days = span.days.map { (day: $0, items: items($0)) }
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                Color.clear.frame(width: Self.gutter, height: 1)
                ForEach(days, id: \.day) { day, items in
                    let whole = items.filter(\.isAllDay)
                    VStack(spacing: 3) {
                        if isWeek { name(day) }
                        // More of them would push the hours off the screen.
                        ForEach(whole.prefix(whole.count > 3 ? 2 : 3)) { block($0, isWeek ? .chip : .line) }
                        if whole.count > 3 { Text("+\(whole.count - 2)").font(.caption2).foregroundStyle(Color(\.secondary)) }
                    }
                    .padding(.horizontal, 1).padding(.bottom, 6).frame(maxWidth: .infinity, alignment: .top)
                }
            }
            .padding(.trailing, 8)
            Color(\.line).frame(height: 1)
            ScrollViewReader { scroller in
                ScrollView {
                    HStack(alignment: .top, spacing: 0) {
                        hours
                        ForEach(days, id: \.day) { day, items in column(span.interval(day), items.filter { !$0.isAllDay }) }
                    }
                    .padding(.trailing, 8).padding(.vertical, 10)
                }
                .onAppear {
                    let hour = days.contains { Day.iso($0.day) == today } ? Calendar.current.component(.hour, from: .now) - 2 : 7
                    scroller.scrollTo(min(max(hour, 0), 23), anchor: UnitPoint(x: 0, y: 0.03))
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private func name(_ day: Date) -> some View {
        let (style, isToday) = (Date.FormatStyle.dateTime.locale(Language.current.locale), Day.iso(day) == today)
        return Button { pick(day) } label: {
            VStack(spacing: 2) {
                Text(day.formatted(style.weekday(.abbreviated))).font(.caption).foregroundStyle(Color(\.secondary))
                Text(day.formatted(style.day())).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(Color(isToday ? \.content : \.text))
                    .frame(width: 30, height: 30).background { if isToday { Circle().fill(Color(\.accent)) } }
            }
            .frame(maxWidth: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(day.formatted(style.weekday(.wide).day().month(.wide)))
    }

    private var hours: some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { hour in
                Text(String(format: "%d:00", hour)).font(.caption2).monospacedDigit().foregroundStyle(Color(\.secondary)).offset(y: -7)
                    .padding(.trailing, 8).frame(width: Self.gutter, height: Self.hour, alignment: .topTrailing).id(hour)
            }
        }
        .accessibilityHidden(true)
    }

    private func column(_ day: DateInterval, _ items: [CalendarItem]) -> some View {
        let slots = DayLayout.slots(items.map { $0.minutes(in: day) })
        return GeometryReader { area in
            ZStack(alignment: .topLeading) {
                ForEach(0..<24, id: \.self) { hour in Color(\.line).opacity(0.8).frame(height: 1).offset(y: Double(hour) * Self.hour) }
                ForEach(Array(zip(items, slots)), id: \.0.id) { item, slot in
                    let (width, height) = ((area.size.width - 2) / Double(slot.lanes), (slot.end - slot.start) / 60 * Self.hour - 2)
                    // Two of them in the column of a week leave no room to break a line.
                    block(item, !isWeek ? .block : .small(lines: slot.lanes > 1 ? 1 : max(Int(height - 6) / 13, 1)))
                        .frame(width: max(width - 1, 1), height: height)
                        .offset(x: 1 + Double(slot.lane) * width, y: slot.start / 60 * Self.hour + 1)
                }
                if Day.iso(day.start) == today {
                    TimelineView(.everyMinute) { context in
                        HStack(spacing: 0) {
                            Circle().fill(.red).frame(width: 7, height: 7)
                            Color.red.frame(height: 1.5)
                        }
                        .offset(x: -3.5, y: context.date.timeIntervalSince(day.start) / 3600 * Self.hour - 3.5)
                    }
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
        }
        .frame(maxWidth: .infinity).frame(height: 24 * Self.hour)
        .overlay(alignment: .leading) { Color(\.line).frame(width: 1) }
        .contentShape(Rectangle())
        .onTapGesture(count: 2, coordinateSpace: .local) { place in
            let half = Int(max(place.y, 0) / Self.hour * 2)
            add(CalendarScreen.NewEntry(day: day.start, time: String(format: "%02d:%02d", min(half / 2, 23), half % 2 * 30)))
        }
    }
}

/// An event or a task as a block of time or as a line above the hours.
struct CalendarBlock: View {
    /// `line` and `chip` have no hour; `chip` and `small` stand in the narrow column of a week.
    enum Style: Equatable { case line, chip, block, small(lines: Int) }

    let item: CalendarItem
    let style: Style
    let open: () -> Void
    let complete: (DatedTask) -> Void
    let pick: (DatedTask) -> Void

    private var isNarrow: Bool { style != .line && style != .block }
    private var fills: Bool { style != .line && style != .chip }

    /// In a narrow column the start of a word says more than the dots of a shortened one.
    @ViewBuilder private var name: some View {
        if !isNarrow {
            Text(item.title).font(.footnote.weight(.medium)).lineLimit(1)
        } else if case .small(let lines) = style, lines > 1, item.title.contains(" ") {
            Text(item.title).font(.system(size: 10.5, weight: .medium)).lineLimit(lines)
        } else {
            Text(item.title).font(.system(size: 10.5, weight: .medium)).lineLimit(1).fixedSize().frame(width: 0, alignment: .leading)
        }
    }

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 6) {
                if !isNarrow {
                    Capsule().fill(Color(item.isTask ? \.accent : \.ring)).frame(width: 3).frame(maxHeight: style == .line ? 16 : .infinity)
                }
                VStack(alignment: .leading, spacing: 1) {
                    name
                    if style == .block, let time = item.time { Text(time).font(.caption2).foregroundStyle(Color(\.secondary)).monospacedDigit().lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, isNarrow ? 3 : 6).padding(.vertical, 3)
            .frame(maxWidth: .infinity, maxHeight: fills ? .infinity : nil, alignment: .topLeading)
            .background(Color(item.isTask ? \.added : \.selection), in: shape)
            // The lines of the hours would show through.
            .background(Color(\.content), in: shape).clipShape(shape).contentShape(shape)
        }
        .buttonStyle(.plain).accessibilityLabel([item.title, item.time].compactMap(\.self).joined(separator: ", "))
        .contextMenu {
            if case .task(let task) = item {
                Button(tr("Mark as done"), systemImage: "checkmark.circle") { complete(task) }
                Button(tr("Pick a date…"), systemImage: "calendar") { pick(task) }
                Button(tr("Open note"), systemImage: "doc.text", action: open)
            }
        }
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: isNarrow ? 5 : 8, style: .continuous) }
}

extension CalendarItem {
    /// At most three, with room for both kinds: true for a task, false for an event.
    static func dots(for items: [Self]) -> [Bool] {
        let tasks = items.count(where: \.isTask)
        let events = min(items.count - tasks, tasks > 0 ? 2 : 3)
        return Array(repeating: false, count: events) + Array(repeating: true, count: min(tasks, 3 - events))
    }

    var isTask: Bool { if case .task = self { true } else { false } }
    var title: String {
        switch self {
        case .event(let event): event.title.isEmpty ? tr("No title") : event.title
        case .task(let item): item.task.text
        }
    }
    var time: String? {
        switch self {
        case .event(let event): event.allDay ? nil : CalendarEvent.time(event.start)
        case .task(let item): item.task.time
        }
    }
}

private struct NewTaskSheet: View {
    let model: PhoneModel
    let entry: CalendarScreen.NewEntry
    let today: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(Day.label(Day.iso(entry.day), time: entry.time).capitalizedFirst).font(.headline)
            // "tomorrow 15:00" in the text wins over the chosen day.
            QuickAdd(model: model, today: today, day: Day.iso(entry.day), time: entry.time, startsFocused: true) { dismiss() }
        }
        .padding(20).padding(.top, 8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(Color(\.text)).presentationDetents([.height(180)]).presentationDragIndicator(.visible)
    }
}

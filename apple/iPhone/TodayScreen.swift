import NoterCore
import SwiftUI

/// Events and tasks of today, what is overdue, and the next week.
struct TodayScreen: View {
    let model: PhoneModel
    @State private var tasks: TodayTasks
    @State private var events: [CalendarEvent] = []
    @State private var today = Day.iso()
    @State private var shownEvent: CalendarEvent?
    @State private var moving: DatedTask?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: PhoneModel) {
        self.model = model
        _tasks = State(initialValue: TodayTasks(model: model))
    }

    var body: some View {
        let rows = tasks.rows
        List {
            VStack(alignment: .leading, spacing: 12) {
                Text(Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Language.current.locale)))
                    .font(.subheadline).foregroundStyle(Color(\.secondary))
                QuickAdd(model: model, today: today)
                if let problem = model.reminders.problem { ReminderProblem(problem: problem) }
                if model.events.isOn, model.events.denied { CalendarProblem() }
            }
            .listRow().listRowSeparator(.hidden)
            if !events.isEmpty {
                SectionTitle(text: tr("Calendar"))
                ForEach(events) { event in AgendaRow(event: event) { shownEvent = event } }
            }
            group(tr("Overdue"), rows.filter { ($0.item.task.due ?? "") < today })
            group(tr("Today"), rows.filter { $0.item.task.due == today })
            group(tr("Next 7 days"), rows.filter { ($0.item.task.due ?? "") > today })
            if rows.isEmpty, events.isEmpty {
                EmptyPlace(symbol: "sun.max", title: tr("Nothing is due in the next 7 days"), detail: tr("Add a task above, or a date next to a checkbox in a note."))
                    .listRow().listRowSeparator(.hidden)
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.26), value: rows.map(\.id))
        .pageList().scrollDismissesKeyboard(.immediately)
        .refreshable { await model.refresh() }
        .navigationTitle(tr("Today"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button(tr("Record a meeting"), systemImage: "mic") { Task { await model.record() } }.disabled(model.recorder.isActive) }
            SettingsButton(model: model)
        }
        .overlay(alignment: .bottom) {
            if model.message == nil, let notice = tasks.notice {
                Notice(text: notice.text, action: (tr("Undo"), { tasks.undo(notice.id) })) { if tasks.notice == notice { tasks.notice = nil } }.id(notice.id)
            }
        }
        .animation(.smooth(duration: 0.25), value: tasks.notice)
        .task(id: "\(today)|\(model.events.revision)") {
            let start = Day.date(today)
            events = await model.events.events(in: DateInterval(start: start, end: Day.date(Day.iso(start, adding: 1))))
        }
        // Also after a night in the background, when no change of the day arrives.
        .onChange(of: model.tasks) { today = Day.iso() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in today = Day.iso() }
        .sheet(item: $shownEvent) { event in EventSheet(model: model, event: event) }
        .sheet(isPresented: Binding(get: { moving != nil }, set: { if !$0 { moving = nil } })) {
            if let item = moving { DateSheet(title: item.task.text) { tasks.move(item, to: $0) } }
        }
    }

    @ViewBuilder private func group(_ title: String, _ rows: [TodayTasks.Row]) -> some View {
        if !rows.isEmpty {
            SectionTitle(text: title)
            ForEach(rows) { row in
                TaskRow(row: row, today: today, toggle: { tasks.toggle(row) }, move: { tasks.move(row.item, to: $0) }, pick: { moving = row.item }, open: { model.push(row.item.path) })
            }
        }
    }
}

/// One line of text that becomes a task, with what Noter understood shown before saving.
struct QuickAdd: View {
    let model: PhoneModel
    let today: String
    /// For a task that says no day or hour itself.
    var day: String?
    var time: String?
    var startsFocused = false
    var onAdded: () -> Void = {}
    @State private var text = ""
    @State private var saving = false
    @FocusState private var focused: Bool

    var body: some View {
        let task = QuickTask.read(text, today: today, day: day, time: time)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "plus").foregroundStyle(Color(\.secondary)).accessibilityHidden(true)
                TextField("", text: $text, prompt: Text(tr("Send offer tomorrow 15:00")).foregroundStyle(Color(\.secondary)))
                    .focused($focused).submitLabel(.done).accessibilityLabel(tr("Add a task"))
                    .onSubmit { task.map(save) }
                if let task {
                    Button { save(task) } label: { Image(systemName: "arrow.up.circle.fill").font(.title2).frame(width: 44, height: 44) }
                        .buttonStyle(.plain).foregroundStyle(Color(\.accent)).accessibilityLabel(tr("Add"))
                }
            }
            .padding(.leading, 14).padding(.trailing, task == nil ? 14 : 4).frame(minHeight: 50)
            .background(Color(\.block), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            if let task {
                HStack(spacing: 8) {
                    Text(Day.label(task.due, time: task.time)).foregroundStyle(Color(\.accent)).monospacedDigit()
                    Text(task.text).lineLimit(1).foregroundStyle(Color(\.secondary))
                }
                .font(.footnote).padding(.leading, 14).accessibilityElement(children: .combine)
            }
        }
        .onAppear { if startsFocused { focused = true } }
    }

    private func save(_ task: QuickTask) {
        guard !saving else { return }
        saving = true
        // Return closes the keyboard, but the next task often follows.
        focused = true
        let typed = text
        Task {
            // The text stays when saving failed, and when the user is already writing the next task.
            let added = await model.add(task)
            if added, text == typed { text = "" }
            saving = false
            if added { onAdded() }
        }
    }
}

struct TaskRow: View {
    let row: TodayTasks.Row
    let today: String
    /// The day whose tasks are listed. It is not repeated in every row.
    var page: String?
    let toggle: () -> Void
    let move: (String) -> Void
    let pick: () -> Void
    let open: () -> Void

    private var task: Checkbox { row.item.task }
    private var done: Bool { row.finished != nil }

    var body: some View {
        HStack(spacing: 2) {
            Button(action: toggle) { Tick(done: done) }.buttonStyle(.plain).padding(.leading, -11)
                .accessibilityLabel(task.text).accessibilityValue(done ? tr("Completed") : tr("Open task")).accessibilityAddTraits(.isToggle)
            Button(action: open) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.text).multilineTextAlignment(.leading)
                    HStack(spacing: 6) {
                        if !when.isEmpty { Text(when).foregroundStyle(Color(\.accent)).monospacedDigit() }
                        if let rule = task.repeats { Image(systemName: "repeat").imageScale(.small).accessibilityLabel(tr("Repeats: \(rule)")) }
                        Text(row.item.title).lineLimit(1)
                    }
                    .font(.footnote).foregroundStyle(Color(\.secondary))
                }
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityHint(tr("Open note"))
        }
        .opacity(done ? 0.45 : 1).animation(.easeOut(duration: 0.18), value: done).listRow()
        .sensoryFeedback(.success, trigger: done) { _, now in now }
        .swipeActions(edge: .trailing) {
            if !done {
                Button(tr("Pick a date…"), systemImage: "calendar", action: pick).tint(Color(\.secondary))
                Button(tr("Tomorrow"), systemImage: "sunrise") { move(Day.iso(adding: 1)) }.tint(Color(\.accent))
            }
        }
        .contextMenu {
            if !done {
                Section(tr("Move to")) {
                    if task.due != today { Button(tr("Today")) { move(today) } }
                    Button(tr("Tomorrow")) { move(Day.iso(adding: 1)) }
                    Button(tr("Next week")) { move(Day.nextMonday()) }
                    Button(tr("Pick a date…"), action: pick)
                }
            }
            Button(tr("Open note"), action: open)
        }
    }

    private var when: String {
        guard let due = task.due, due != page ?? today else { return task.time ?? "" }
        return Day.label(due, time: task.time)
    }
}

/// Picks a day and tells it as ISO text.
struct DateSheet: View {
    let title: String
    var start = Date.now
    let onPick: (String) -> Void
    @State private var picked = Date.now
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                DatePicker(tr("Date"), selection: $picked, displayedComponents: .date).datePickerStyle(.graphical).labelsHidden().padding(.horizontal, 12)
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(tr("Save")) { dismiss(); onPick(Day.iso(picked)) } }
            }
        }
        .onAppear { picked = start }
        .tint(Color(\.accent)).presentationDetents([.medium, .large])
    }
}

// MARK: Events

struct AgendaRow: View {
    let event: CalendarEvent
    let open: () -> Void
    @ScaledMetric(relativeTo: .footnote) private var timeWidth = 52.0

    var body: some View {
        TimelineView(.everyMinute) { context in
            let (over, now) = (event.end <= context.date && !event.allDay, !event.allDay && event.start <= context.date && context.date < event.end)
            Button(action: open) {
                HStack(spacing: 12) {
                    Text(event.allDay ? tr("all day") : CalendarEvent.time(event.start)).font(.footnote).monospacedDigit()
                        .foregroundStyle(Color(now ? \.accent : \.secondary)).frame(minWidth: timeWidth, alignment: .leading)
                    Capsule().fill(Color(now ? \.accent : \.ring)).frame(width: 3, height: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.title.isEmpty ? tr("No title") : event.title).lineLimit(2)
                        if let place = event.place { Text(place).font(.footnote).foregroundStyle(Color(\.secondary)).lineLimit(1) }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).opacity(over ? 0.5 : 1).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .listRow()
    }
}

struct EventSheet: View {
    let model: PhoneModel
    let event: CalendarEvent
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(event.title.isEmpty ? tr("No title") : event.title).font(.title2.weight(.bold))
                    Text(event.when).foregroundStyle(Color(\.secondary)).monospacedDigit()
                }
                if let place = event.place { Label(place, systemImage: "mappin.and.ellipse") }
                if !event.people.isEmpty { Label(event.people.joined(separator: ", "), systemImage: "person.2") }
                Label(event.calendar, systemImage: "calendar")
                VStack(spacing: 10) {
                    Button(model.meetingNote(for: event) == nil ? tr("Create a meeting note") : tr("Open the meeting note")) {
                        dismiss()
                        Task { await model.openMeetingNote(for: event) }
                    }
                    .buttonStyle(WideButton())
                    if !model.recorder.isActive {
                        Button(tr("Record")) {
                            dismiss()
                            Task {
                                await model.openMeetingNote(for: event)
                                if let note = model.meetingNote(for: event) { await model.record(in: note) }
                            }
                        }
                        .buttonStyle(WideButton(quiet: true))
                    }
                    if let link = event.link, ["http", "https"].contains(link.scheme?.lowercased()) {
                        Button(tr("Open the link")) { openURL(link) }.buttonStyle(WideButton(quiet: true))
                    }
                }
                .padding(.top, 8)
            }
            .labelStyle(.titleAndIcon).font(.body).foregroundStyle(Color(\.text)).frame(maxWidth: .infinity, alignment: .leading).padding(24)
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
}

// MARK: Permissions

/// Tells what is blocked and leads to the settings of the system.
private struct Blocked: View {
    let text: String
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text).foregroundStyle(Color(\.secondary))
            Button(tr("Open Settings")) { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
                .buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(Color(\.accent)).frame(minHeight: 44)
        }
        .font(.subheadline)
    }
}

struct ReminderProblem: View {
    let problem: Reminders.Problem

    var body: some View {
        switch problem {
        case .denied: Blocked(text: tr("Reminders are blocked. Allow notifications for Noter in the Settings app."))
        case .failed(let detail): Text(tr("Reminders could not be set: \(detail)")).font(.subheadline).foregroundStyle(Color(\.secondary))
        }
    }
}

struct CalendarProblem: View {
    var body: some View { Blocked(text: tr("Noter may not read your calendars. Allow full access for Noter in the Settings app.")) }
}

import NoterCore
import SwiftUI

/// A week from its end: what was done, what is late, and checkboxes nobody gave a day to.
struct ReviewView: View {
    let model: AppModel
    @State private var tasks: TodayTasks
    @State private var anchor = Date.now
    @State private var today = Day.iso()
    @State private var review: Review?

    init(model: AppModel) {
        self.model = model
        _tasks = State(initialValue: TodayTasks(model: model))
    }

    private struct Key: Equatable {
        let range: DateInterval
        let notes: [Int64]
    }

    private var week: CalendarSpan { CalendarSpan(mode: .week, anchor: anchor) }
    private var isThisWeek: Bool { week.range == CalendarSpan(mode: .week, anchor: Day.date(today)).range }

    var body: some View {
        let late = isThisWeek ? tasks.rows.filter { ($0.item.task.due ?? "") < today } : []
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                header
                if let review {
                    if review.finished.isEmpty, review.loose.isEmpty, review.notes.isEmpty, late.isEmpty {
                        EmptyState(symbol: SidebarPart.review.symbol, title: tr("Nothing happened in this week")).padding(.top, 60)
                    } else {
                        numbers(review, late: late.count)
                        finished(review.finished)
                        if !late.isEmpty { overdue(late) }
                        loose(review.loose)
                        notes(review.notes)
                    }
                }
            }
            .frame(maxWidth: 580, alignment: .leading).padding(.horizontal, 44).padding(.top, 60).padding(.bottom, 90).frame(maxWidth: .infinity)
        }
        .background(PaneBackground(color: \.content, from: .window))
        .overlay(alignment: .bottom) {
            if model.message == nil, let notice = tasks.notice {
                UndoBar(text: notice.text, id: notice.id) { tasks.undo(notice.id) } end: { if tasks.notice == notice { tasks.notice = nil } }
            }
        }
        .task(id: Key(range: week.range, notes: model.notes.map(\.modifiedMs))) {
            let (first, last) = (Day.iso(week.range.start), Day.iso(week.range.end, adding: -1))
            let found = await model.attempt { try $0.review(from: first, to: last) }
            if !Task.isCancelled { review = found }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in today = Day.iso() }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(tr("Review")).font(.system(size: 30, weight: .bold)).tracking(-0.6)
                Text(isThisWeek ? tr("This week") + " · " + days : days).font(.system(size: 15)).foregroundStyle(Color(\.secondary)).contentTransition(.opacity)
            }
            Spacer()
            HStack(spacing: 0) {
                IconButton(symbol: "chevron.left", label: tr("Earlier")) { anchor = week.moved(by: -1).anchor }.keyboardShortcut(.leftArrow, modifiers: .command)
                IconButton(symbol: "chevron.right", label: tr("Later")) { anchor = week.moved(by: 1).anchor }.keyboardShortcut(.rightArrow, modifiers: .command)
                    .disabled(isThisWeek).opacity(isThisWeek ? 0.35 : 1)
            }
            .padding(3).floating()
        }
    }

    private var days: String {
        guard let (first, last) = week.days.first.flatMap({ first in week.days.last.map { (first, $0) } }), first < last else { return "" }
        return (first..<last).formatted(Date.IntervalFormatStyle(locale: Language.current.locale).day().month(.wide))
    }

    private func numbers(_ review: Review, late: Int) -> some View {
        HStack(alignment: .top, spacing: 36) {
            number(review.finished.count, tr("Finished"))
            if isThisWeek { number(late, tr("Overdue")) }
            number(review.loose.reduce(0) { $0 + $1.tasks.count }, tr("Without a date"))
            number(review.notes.count, tr("Changed notes"))
        }
    }

    private func number(_ count: Int, _ name: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(count)").font(.system(size: 26, weight: .semibold)).monospacedDigit().contentTransition(.numericText())
            Text(name).font(.system(size: 13)).foregroundStyle(Color(\.secondary))
        }
        .accessibilityElement(children: .combine)
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(\.secondary)).padding(.bottom, 8).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func finished(_ tasks: [FinishedTask]) -> some View {
        let days = Dictionary(grouping: tasks, by: \.on).sorted { $0.key > $1.key }
        if !days.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                title(tr("Finished"))
                ForEach(days, id: \.key) { day, tasks in
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        Text(Day.date(day).formatted(.dateTime.weekday(.abbreviated).day().locale(Language.current.locale))).font(.system(size: 13)).foregroundStyle(Color(\.secondary))
                            .monospacedDigit().frame(width: 58, alignment: .leading)
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(tasks.enumerated()), id: \.offset) { _, task in row(task.text, detail: task.title, path: task.path) }
                        }
                    }
                    .padding(.vertical, 5).overlay(alignment: .top) { Color(\.line).frame(height: 1) }
                }
            }
        }
    }

    private func overdue(_ rows: [TodayTasks.Row]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            title(tr("Overdue"))
            ForEach(rows) { row in
                TaskRow(row: row, today: today, toggle: { tasks.toggle(row) }, move: { tasks.move(row.item, to: $0) }, open: { Task { await model.show(row.item.path) } })
            }
        }
    }

    @ViewBuilder private func loose(_ notes: [LooseTasks]) -> some View {
        if !notes.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                title(tr("Without a date"))
                Text(tr("Open checkboxes in notes from this week. Nothing reminds you of them.")).font(.system(size: 13)).foregroundStyle(Color(\.secondary)).padding(.bottom, 10)
                ForEach(notes, id: \.path) { note in
                    VStack(alignment: .leading, spacing: 0) {
                        row(note.title, path: note.path, strong: true)
                        ForEach(Array(note.tasks.prefix(5).enumerated()), id: \.offset) { _, task in
                            HStack(alignment: .firstTextBaseline, spacing: 9) {
                                Circle().stroke(Color(\.ring), lineWidth: 1.2).frame(width: 10, height: 10).accessibilityHidden(true)
                                Text(task).font(.system(size: 14)).lineLimit(2)
                            }
                            .padding(.vertical, 4)
                        }
                        if note.tasks.count > 5 { Text(tr("\(note.tasks.count - 5) more")).font(.system(size: 13)).foregroundStyle(Color(\.secondary)).padding(.vertical, 4) }
                    }
                    .padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading).overlay(alignment: .top) { Color(\.line).frame(height: 1) }
                }
            }
        }
    }

    @ViewBuilder private func notes(_ notes: [NoteSummary]) -> some View {
        if !notes.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                title(tr("Changed notes"))
                ForEach(notes, id: \.path) { note in
                    row(note.title, detail: note.changed, path: note.path).padding(.vertical, 5).overlay(alignment: .top) { Color(\.line).frame(height: 1) }
                }
            }
        }
    }

    private func row(_ text: String, detail: String? = nil, path: String, strong: Bool = false) -> some View {
        Button { Task { await model.show(path) } } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(text).font(.system(size: strong ? 14 : 14.5, weight: strong ? .semibold : .regular)).multilineTextAlignment(.leading).lineLimit(2)
                Spacer(minLength: 0)
                if let detail { Text(detail).font(.system(size: 13)).foregroundStyle(Color(\.secondary)).lineLimit(1) }
            }
            .padding(.vertical, 5).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(tr("Open note"))
    }
}

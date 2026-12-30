import AppIntents
import SwiftUI
import WidgetKit

struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "today", provider: TodayProvider()) { TodayWidgetView(entry: $0).widgetStyle().widgetURL(TodayLink.url) }
            .configurationDisplayName(tr("Today")).description(tr("What is due today and what is late. Tap a circle to complete a task."))
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular])
    }
}

nonisolated struct TodayEntry: TimelineEntry {
    let date: Date
    /// Nil until Noter has opened a folder.
    let rows: [AppGroup.Row]?
}

nonisolated struct TodayProvider: TimelineProvider {
    func placeholder(in context: Context) -> TodayEntry { TodayEntry(date: .now, rows: []) }
    func getSnapshot(in context: Context, completion: @escaping (TodayEntry) -> Void) { completion(entry(at: .now)) }

    /// The app sends changes. By itself only the day changes.
    func getTimeline(in context: Context, completion: @escaping (Timeline<TodayEntry>) -> Void) {
        AppGroup.shared?.useLanguage()
        let today = Calendar.current.startOfDay(for: .now)
        let days = (1...6).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: today) }
        completion(Timeline(entries: ([Date.now] + days).map(entry), policy: .atEnd))
    }

    private func entry(at date: Date) -> TodayEntry {
        TodayEntry(date: date, rows: AppGroup.shared.flatMap { group in group.snapshot() == nil ? nil : group.rows(on: Day.iso(date)) })
    }
}

struct TodayWidgetView: View {
    let entry: TodayEntry
    @Environment(\.widgetFamily) private var family

    private var limit: Int { switch family { case .systemLarge: 10; case .accessoryRectangular: 2; default: 3 } }

    var body: some View {
        let rows = entry.rows ?? []
        let open = rows.filter { !$0.done }.count
        VStack(alignment: .leading, spacing: family == .accessoryRectangular ? 1 : 0) {
            HStack(spacing: 6) {
                Text(tr("Today")).font(.headline)
                if open > 0 { Text("\(open)").font(.subheadline).foregroundStyle(Color(\.secondary)).monospacedDigit() }
                Spacer(minLength: 0)
                if family != .accessoryRectangular {
                    Button(intent: QuickStartIntent(.task)) { Image(systemName: "plus").font(.body.weight(.medium)).frame(width: 32, height: 28, alignment: .trailing).contentShape(Rectangle()) }
                        .buttonStyle(.plain).foregroundStyle(Color(\.accent)).accessibilityLabel(tr("New Task"))
                }
            }
            .padding(.bottom, family == .accessoryRectangular ? 0 : 4)
            if rows.isEmpty {
                Text(entry.rows == nil ? tr("Open Noter once to see your tasks here.") : tr("Nothing is due today"))
                    .font(.subheadline).foregroundStyle(Color(\.secondary)).padding(.top, 2)
            }
            ForEach(rows.prefix(limit)) { row in
                if family == .accessoryRectangular { Text(row.task.text).font(.subheadline).lineLimit(1).strikethrough(row.done) } else { line(row) }
            }
            if family != .accessoryRectangular {
                Spacer(minLength: 0)
                if rows.count > limit { Text(tr("\(rows.count - limit) more")).font(.caption).foregroundStyle(Color(\.secondary)) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func line(_ row: AppGroup.Row) -> some View {
        HStack(spacing: 8) {
            Button(intent: CompleteTaskIntent(row.id)) {
                Image(systemName: row.done ? "checkmark.circle.fill" : "circle").font(.title3.weight(.light)).foregroundStyle(Color(row.done ? \.secondary : \.ring))
                    .contentTransition(.symbolEffect(.replace)).frame(width: 24, height: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(row.task.text).accessibilityValue(row.done ? tr("Completed") : tr("Open task"))
            Text(row.task.text).font(.subheadline).lineLimit(1).opacity(row.done ? 0.45 : 1).frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
            if family != .systemSmall, let when = when(row.task) { Text(when).font(.caption).foregroundStyle(Color(\.accent)).monospacedDigit().opacity(row.done ? 0.45 : 1) }
        }
        .frame(minHeight: 30)
    }

    private func when(_ task: Snapshot.Task) -> String? {
        guard task.due < Day.iso(entry.date) else { return task.time }
        return Day.date(task.due).formatted(.dateTime.day().month(.abbreviated).locale(Language.current.locale))
    }
}

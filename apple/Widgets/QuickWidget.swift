import AppIntents
import SwiftUI
import WidgetKit

/// Two buttons that open Noter ready to write.
struct QuickWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "quick", provider: QuickProvider()) { _ in QuickWidgetView().widgetStyle() }
            .configurationDisplayName(tr("New")).description(tr("Start a task or a note.")).supportedFamilies([.systemSmall])
    }
}

nonisolated struct QuickEntry: TimelineEntry { let date: Date }

/// Nothing in it changes.
nonisolated struct QuickProvider: TimelineProvider {
    func placeholder(in context: Context) -> QuickEntry { QuickEntry(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (QuickEntry) -> Void) { completion(QuickEntry(date: .now)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<QuickEntry>) -> Void) {
        AppGroup.shared?.useLanguage()
        completion(Timeline(entries: [QuickEntry(date: .now)], policy: .never))
    }
}

private struct QuickWidgetView: View {
    var body: some View {
        VStack(spacing: 8) {
            button(tr("New Task"), "checkmark.circle", .task)
            button(tr("New Note"), "square.and.pencil", .note)
        }
    }

    private func button(_ title: String, _ symbol: String, _ thing: QuickStart) -> some View {
        Button(intent: QuickStartIntent(thing)) {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(Color(\.accent)).frame(width: 22)
                Text(title).font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(\.block), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

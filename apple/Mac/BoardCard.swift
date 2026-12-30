import NoterCore
import SwiftUI

/// Text of a card as a reader sees it: links work, dates are short, further lines keep their marks.
enum CardText {
    private static let noteLink = "noter-note"
    private static let dateLink = "noter-date"

    /// With a calendar before each date, so that a date next to a link does not read as one.
    static func text(_ content: String) -> Text {
        let shown = attributed(content)
        return shown.runs.reduce(Text(verbatim: "")) { text, run in
            let part = Text(AttributedString(shown[run.range]))
            return run.foregroundColor == nil ? text + part : text + Text(Image(systemName: "calendar")).font(.system(size: 11.5)).foregroundColor(Color(\.accent)) + Text(verbatim: "\u{A0}") + part
        }
    }

    static func attributed(_ text: String, now: Date = .now, language: Language = .current) -> AttributedString {
        let lines = text.replacing("<br>", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).enumerated().map { index, line in
            index == 0 ? String(line) : item(String(line))
        }
        var markdown = lines.joined(separator: "\n")
        markdown.replace(#/!?\[\[([^\[\]|#\n]+)(#[^\[\]|\n]*)?(?:\|([^\[\]\n]*))?\]\]/#) { found in
            let name = found.1.trimmingCharacters(in: .whitespaces)
            let shown = found.3.map(String.init) ?? name
            return "[\(shown)](\(noteLink):\(name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))"
        }
        // The plugins write a date either as `📅 2026-12-30 🕒 15:00` or as `@{2026-12-30} @@{15:00}`.
        for pattern in [#/📅 ?(\d{4})-(\d{2})-(\d{2})(?: ?🕒 ?(\d{1,2}:\d{2}))?/#, #/@\{(\d{4})-(\d{2})-(\d{2})\}(?: ?@@\{(\d{1,2}:\d{2})\})?/#] {
            markdown.replace(pattern) { found in
                let time = found.4.map(String.init)
                let label = MarkdownStyle.dateLabel(year: String(found.1), month: String(found.2), day: String(found.3), time: time, now: now, language: language)
                return label.map { "[\($0)](\(dateLink):)" } ?? String(found.0)
            }
        }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var result = try? AttributedString(markdown: markdown, options: options) else { return AttributedString(text) }
        for run in result.runs where run.link?.scheme == dateLink {
            result[run.range].link = nil
            result[run.range].foregroundColor = Color(\.accent)
        }
        return result
    }

    private static func item(_ line: String) -> String {
        for (mark, shown) in [("- [ ] ", "○ "), ("- [x] ", "✓ "), ("- [X] ", "✓ "), ("- ", "• ")] {
            let content = line.drop { $0 == " " || $0 == "\t" }
            if content.hasPrefix(mark) { return line.prefix(line.count - content.count) + shown + content.dropFirst(mark.count) }
        }
        return line
    }

    static func target(of url: URL) -> LinkTarget {
        if url.scheme == noteLink {
            return LinkTarget(name: String(url.absoluteString.dropFirst(noteLink.count + 1)).removingPercentEncoding ?? "", wiki: true)
        }
        let address = url.absoluteString
        return LinkTarget(name: address.removingPercentEncoding ?? address, wiki: false)
    }
}

struct CardView: View {
    let item: CardItem
    var focused = false
    let onComplete: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Button(action: onComplete) {
                Image(systemName: item.card.done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14.5))
                    .foregroundStyle(Color(item.card.done ? \.secondary : \.ring))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.card.done ? tr("Mark as not done") : tr("Mark as done"))
            CardText.text(item.card.text)
                .font(.system(size: 13.5)).lineSpacing(3).tint(Color(\.accent))
                .opacity(item.card.done ? 0.55 : 1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .cardSurface(outline: focused ? \.accent : hovered ? \.ring : \.line)
        .onHover { hovered = $0 }
    }
}

extension View {
    func cardSurface(outline: KeyPath<Theme.Type, NSColor> = \.line) -> some View { modifier(CardSurface(outline: outline)) }
}

private struct CardSurface: ViewModifier {
    let outline: KeyPath<Theme.Type, NSColor>
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        content.padding(.horizontal, 11).padding(.vertical, 10)
            // On a dark board a card is lighter than its column, on a light one it is white.
            .background(Color(scheme == .dark ? \.selection : \.content), in: shape)
            .overlay(shape.strokeBorder(Color(outline).opacity(0.8)))
            .contentShape(shape)
    }
}

/// Finds a note to link to a card.
struct NotePicker: View {
    let notes: [NoteSummary]
    let onPick: (NoteSummary) -> Void
    @State private var query = ""
    @FocusState private var focused: Bool

    var body: some View {
        let found = Array(notes.lazy.filter { query.isEmpty || $0.title.localizedStandardContains(query) }.prefix(8))
        VStack(alignment: .leading, spacing: 6) {
            TextField(tr("Find a note"), text: $query).textFieldStyle(.plain).font(.system(size: 13.5)).focused($focused)
                .padding(.horizontal, 10).frame(height: 32).background(Color(\.text).opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                .onSubmit { found.first.map(onPick) }
            ForEach(found, id: \.path) { note in
                Button { onPick(note) } label: {
                    Text(note.title).font(.system(size: 13.5)).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).frame(height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if found.isEmpty { Text(tr("No such note.")).font(.system(size: 13)).foregroundStyle(Color(\.secondary)).padding(.horizontal, 10).frame(height: 30) }
        }
        .padding(10).frame(width: 260)
        .onAppear { focused = true }
    }
}

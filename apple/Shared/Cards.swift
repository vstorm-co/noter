import NoterCore
import SwiftUI

/// What a card shows apart from its name. The names are written in the file of the board.
enum CardField: Hashable, Identifiable {
    case checkbox, description, date, priority, tags, steps, preview
    /// A property of the linked note.
    case note(String)

    static let own: [Self] = [.checkbox, .description, .date, .priority, .tags, .steps]
    static let usual = Set(own)
    private static let notePrefix = "note."

    init?(_ name: String) {
        if name.hasPrefix(Self.notePrefix) { self = .note(String(name.dropFirst(Self.notePrefix.count))); return }
        guard let known = (Self.own + [.preview]).first(where: { $0.id == name }) else { return nil }
        self = known
    }

    var id: String {
        switch self {
        case .checkbox: "checkbox"
        case .description: "description"
        case .date: "date"
        case .priority: "priority"
        case .tags: "tags"
        case .steps: "steps"
        case .preview: "preview"
        case .note(let name): Self.notePrefix + name
        }
    }

    var title: String {
        switch self {
        case .checkbox: tr("Checkbox")
        case .description: tr("Description")
        case .date: tr("Date and repeating")
        case .priority: tr("Priority")
        case .tags: tr("Tags")
        case .steps: tr("Checklist progress")
        case .preview: tr("Beginning of the text")
        case .note(let name): Property.title(name, standard: nil)
        }
    }

    var symbol: String {
        switch self {
        case .checkbox: "checkmark.circle"
        case .description: "text.alignleft"
        case .date: "calendar"
        case .priority: "flag"
        case .tags: "number"
        case .steps: "checklist"
        case .preview: "doc.text"
        case .note: "tag"
        }
    }
}

/// What the cards of one board show, and the notes they are linked to.
struct CardDetails: Equatable {
    var fields = CardField.usual
    var notes: [String: CardNote] = [:]

    func shows(_ field: CardField) -> Bool { fields.contains(field) }
    func notes(for card: BoardCard) -> [CardNote] { card.links.compactMap { notes[$0] } }

    struct Label: Equatable {
        let id: String
        var symbol: String?
        let text: String
        var strong = false
    }

    /// The short values under the name of a card.
    func labels(for card: BoardCard) -> [Label] {
        var result: [Label] = []
        if shows(.priority), let priority = card.priority {
            let names = [tr("Highest"), tr("High"), tr("Medium"), tr("Low"), tr("Lowest")]
            result.append(Label(id: "priority", symbol: priority < 3 ? "flag.fill" : "flag", text: names[Int(priority) - 1], strong: priority < 3 && !card.done))
        }
        if shows(.date), let due = card.due {
            result.append(Label(id: "date", symbol: card.repeats == nil ? "calendar" : "repeat", text: Day.label(due, time: card.time), strong: due <= Day.iso() && !card.done))
        }
        if shows(.steps), card.steps > 0 { result.append(Label(id: "steps", symbol: "checklist", text: "\(card.stepsDone)/\(card.steps)")) }
        if shows(.tags) { result += card.tags.map { Label(id: "#" + $0, text: "#" + $0) } }
        for property in notes(for: card).first?.properties ?? [] where shows(.note(property.standard ?? property.name)) {
            let value = property.values.map { property.kind == .date ? Day.label($0) : $0 }.joined(separator: ", ")
            guard !value.isEmpty else { continue }
            switch property.kind {
            case .checkbox: result.append(Label(id: "note." + property.name, symbol: value == "true" ? "checkmark.square" : "square", text: property.title))
            case .other: break
            default: result.append(Label(id: "note." + property.name, symbol: Property.symbol(property.kind, standard: property.standard), text: value))
            }
        }
        return result
    }
}

/// Text of a card as a reader sees it: links work, dates are short, further lines keep their marks.
enum CardText {
    private static let noteLink = "noter-note"
    private static let dateLink = "noter-date"

    /// With a calendar before each date, so that a date next to a link does not read as one.
    /// A description can begin with a list; the name of a card does not.
    static func text(_ content: String, isDescription: Bool = false) -> Text {
        let shown = attributed(content, isDescription: isDescription)
        return shown.runs.reduce(Text(verbatim: "")) { text, run in
            let part = Text(AttributedString(shown[run.range]))
            return run.foregroundColor == nil ? text + part : text + Text(Image(systemName: "calendar")).font(.system(size: 11.5)).foregroundColor(Color(\.accent)) + Text(verbatim: "\u{A0}") + part
        }
    }

    static func attributed(_ text: String, isDescription: Bool = false, now: Date = .now, language: Language = .current) -> AttributedString {
        let lines = text.replacing("<br>", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).enumerated().map { index, line in
            index == 0 && !isDescription ? String(line) : item(String(line))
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

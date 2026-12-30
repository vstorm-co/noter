import Foundation

/// A piece of Markdown that can be picked after typing `/`.
struct Component: Identifiable {
    enum Insert {
        /// Turns the current line into something else, keeping its text.
        case line(String)
        /// Lines of their own; `select` is the part to type over, or the place of the caret.
        case block(String, select: NSRange)
        case text(String)
        case link
        case file
        /// Records into the open note.
        case recording
    }

    let title: String
    let symbol: String
    /// The first word is the one shown in the menu.
    let words: [String]
    let insert: Insert
    var id: String { words[0] }

    static func all(now: Date = .now) -> [Self] {
        func due(_ days: Int) -> Insert {
            let date = Calendar.current.date(byAdding: .day, value: days, to: now) ?? now
            return .text("📅 " + date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()) + " ")
        }
        let column = tr("Column")
        return [
            Self(title: tr("Task"), symbol: "checkmark.circle", words: ["task", "zadanie", "todo", "checkbox"], insert: .line("- [ ] ")),
            Self(title: tr("List"), symbol: "list.bullet", words: ["list", "lista", "bullet", "punkt"], insert: .line("- ")),
            Self(title: tr("Numbered list"), symbol: "list.number", words: ["number", "numerowana", "1", "ol"], insert: .line("1. ")),
            Self(title: tr("Heading 1"), symbol: "textformat.size.larger", words: ["h1", "nagłówek 1", "heading 1"], insert: .line("# ")),
            Self(title: tr("Heading 2"), symbol: "textformat.size", words: ["h2", "nagłówek 2", "heading 2"], insert: .line("## ")),
            Self(title: tr("Heading 3"), symbol: "textformat.size.smaller", words: ["h3", "nagłówek 3", "heading 3"], insert: .line("### ")),
            Self(title: tr("Quote"), symbol: "text.quote", words: ["quote", "cytat"], insert: .line("> ")),
            Self(title: tr("Callout"), symbol: "exclamationmark.bubble", words: ["note", "uwaga", "callout"], insert: .line("> [!note] ")),
            Self(title: tr("Code"), symbol: "chevron.left.forwardslash.chevron.right", words: ["code", "kod"], insert: .block("```\n\n```", select: NSRange(location: 4, length: 0))),
            Self(title: tr("Table"), symbol: "tablecells", words: ["table", "tabela"], insert: .block("| \(column) | \(column) |\n| --- | --- |\n|  |  |", select: NSRange(location: 2, length: column.utf16.count))),
            Self(title: tr("Divider"), symbol: "minus", words: ["line", "linia", "divider", "hr"], insert: .block("***\n", select: NSRange(location: 4, length: 0))),
            Self(title: tr("Due today"), symbol: "calendar", words: ["today", "dziś", "termin dziś"], insert: due(0)),
            Self(title: tr("Due tomorrow"), symbol: "calendar.badge.clock", words: ["tomorrow", "jutro", "termin jutro"], insert: due(1)),
            Self(title: tr("Link to a note"), symbol: "link", words: ["link", "notatka"], insert: .link),
            Self(title: tr("Picture or file"), symbol: "photo", words: ["image", "zdjęcie", "obraz", "plik", "pdf", "file"], insert: .file),
            Self(title: tr("Recording"), symbol: "record.circle", words: ["record", "nagraj", "nagranie"], insert: .recording),
        ]
    }

    private static func plain(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "ł", with: "l").folding(options: .diacriticInsensitive, locale: nil)
    }

    func matches(_ typed: String) -> Bool { words.contains { Self.plain($0).hasPrefix(Self.plain(typed)) } }
    func isCalled(_ typed: String) -> Bool { words.contains { Self.plain($0) == Self.plain(typed) } }
}

extension Component {
    /// What to put into a note, and the part to type over or the place of the caret afterwards.
    struct Edit: Equatable {
        let range: NSRange
        let text: String
        let select: NSRange
    }

    /// `typed` is the `/` with what follows it, on `line`. Nil when something has to be chosen or recorded first.
    func edit(_ text: NSString, typed: NSRange, line: NSRange) -> Edit? {
        let start = typed.location
        func after(_ range: NSRange, _ new: String) -> Edit { Edit(range: range, text: new, select: NSRange(location: range.location + new.utf16.count, length: 0)) }
        switch insert {
        case .line(let prefix):
            let old = text.substring(with: line).trimmingCharacters(in: .newlines)
            let item = ListItem(old)
            let heading = old.prefix { $0 == "#" }.count
            let known = item?.length ?? (old.hasPrefix("> ") ? 2 : (1...6).contains(heading) && old.dropFirst(heading).first == " " ? heading + 1 : 0)
            let length = min(known, start - line.location)
            let lead = item.map { String(old.prefix($0.indent)) } ?? ""
            let kept = text.substring(with: NSRange(location: line.location + length, length: start - line.location - length))
            return after(NSRange(location: line.location, length: NSMaxRange(typed) - line.location), (ListItem(prefix) != nil ? lead : "") + prefix + kept)
        case .block(let block, let select):
            let before = start == line.location ? "" : "\n"
            let isLast = NSMaxRange(typed) >= line.location + text.substring(with: line).trimmingCharacters(in: .newlines).utf16.count
            return Edit(range: typed, text: before + block + (isLast || block.hasSuffix("\n") ? "" : "\n"),
                        select: NSRange(location: start + before.utf16.count + select.location, length: select.length))
        case .text(let new): return after(typed, new)
        case .link, .file, .recording: return nil
        }
    }
}

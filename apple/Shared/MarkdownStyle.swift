import Foundation
import SwiftUI
import UniformTypeIdentifiers

nonisolated struct FieldLabel: Hashable {
    let symbol: String
    let text: String
    /// Grey instead of blue: worth knowing, but not a deadline.
    var quiet = false
}

nonisolated extension NSAttributedString.Key {
    /// Markdown markers that disappear while the caret is in another paragraph. False for what is only for programs and never stays visible.
    static let marker = Self("noter.marker")
    /// A checkbox or bullet drawn in place of its characters.
    static let widget = Self("noter.widget")
    static let target = Self("noter.target")
    static let picture = Self("noter.picture")
    /// Lines with a background: code and quotes.
    static let block = Self("noter.block")
    /// A short background behind inline code and highlights.
    static let pill = Self("noter.pill")
    static let rule = Self("noter.rule")
    /// The level of a heading, on its whole line.
    static let heading = Self("noter.heading")
    /// A `FieldLabel` shown instead of a task's date or repeat rule while the caret is elsewhere.
    static let date = Self("noter.date")
    /// The language of the code, empty when none is named. Set on lines after which the block is open, so an edit does not
    /// need to read the note from the start.
    static let fence = Self("noter.fence")
}

nonisolated enum Widget: Int { case open, done, bullet }
nonisolated enum Block: Int { case code, quote }

nonisolated final class LinkTarget: NSObject, Sendable {
    let name: String
    let wiki: Bool
    /// Seconds from the start of a recording.
    let moment: TimeInterval?

    init(name: String, wiki: Bool, moment: TimeInterval? = nil) { (self.name, self.wiki, self.moment) = (name, wiki, moment) }

    var isSound: Bool { UTType(filenameExtension: (name as NSString).pathExtension)?.conforms(to: .audio) == true }
}

nonisolated enum TextFace: String, CaseIterable, Identifiable, Sendable {
    case system, serif, rounded, mono

    var id: String { rawValue }
    var name: String {
        switch self {
        case .system: tr("System")
        case .serif: tr("Serif")
        case .rounded: tr("Rounded")
        case .mono: tr("Monospaced")
        }
    }

    func font(_ size: CGFloat, _ weight: PlatformFont.Weight = .regular) -> PlatformFont {
        let font = PlatformFont.systemFont(ofSize: size, weight: weight)
        let design: PlatformFontDescriptor.SystemDesign = switch self {
        case .system: .default
        case .serif: .serif
        case .rounded: .rounded
        case .mono: .monospaced
        }
        guard self != .system, let descriptor = font.fontDescriptor.withDesign(design) else { return font }
        #if os(macOS)
        return PlatformFont(descriptor: descriptor, size: size) ?? font
        #else
        return PlatformFont(descriptor: descriptor, size: size)
        #endif
    }
}

/// How the user wants notes to look. The numbers multiply the standard distances.
nonisolated struct TextStyle: Equatable, Sendable {
    var face = TextFace.system
    var lines = 1.0
    var paragraphs = 1.0
    var headings = 1.0
    /// Markdown signs stay visible everywhere, not only in the paragraph with the caret.
    var showsSigns = false
}

/// `TextStyle` as it is saved, for views.
struct TextStyleSetting: DynamicProperty {
    @AppStorage("textFace") var face = TextFace.system
    @AppStorage("lineSpacing") var lines = 1.0
    @AppStorage("paragraphSpacing") var paragraphs = 1.0
    @AppStorage("headingSize") var headings = 1.0
    @AppStorage("showsMarkdown") var showsSigns = false

    var style: TextStyle { TextStyle(face: face, lines: lines, paragraphs: paragraphs, headings: headings, showsSigns: showsSigns) }
}

/// Fonts and distances of Markdown. The Mac draws the standard ones larger when the user wants; the iPhone makes its own
/// for the text size of the system.
final class MarkdownLook {
    static let standard = MarkdownLook(scale: 1)
    static let blockInset: CGFloat = 16

    let scale: CGFloat
    let style: TextStyle
    var size: CGFloat { MarkdownStyle.size * scale }
    let body: PlatformFont
    let mono: PlatformFont
    let quote: PlatformFont
    /// The lines that open and close a block of code.
    let fence: PlatformFont
    /// Digits of one width, so the text of a numbered list lines up.
    let digits: PlatformFont
    private(set) var plain = NSParagraphStyle()
    private(set) var blank = NSParagraphStyle()
    private(set) var base: [NSAttributedString.Key: Any] = [:]

    init(scale: CGFloat, style: TextStyle = TextStyle()) {
        (self.scale, self.style) = (scale, style)
        body = style.face.font(MarkdownStyle.size * scale)
        mono = .monospacedSystemFont(ofSize: 13.5 * scale, weight: .regular)
        quote = style.face.font(15.5 * scale)
        fence = .monospacedSystemFont(ofSize: 10 * scale, weight: .regular)
        digits = style.face == .system ? .monospacedDigitSystemFont(ofSize: MarkdownStyle.size * scale, weight: .regular) : body
        (plain, blank) = (paragraph(), paragraph(height: MarkdownStyle.gap * style.paragraphs))
        base = [.font: body, .foregroundColor: Theme.text, .paragraphStyle: plain]
    }

    func heading(_ size: CGFloat) -> PlatformFont { style.face.font(size * scale * style.headings, .semibold) }

    /// The height of a line of text.
    func line(_ height: CGFloat = MarkdownStyle.lineHeight) -> CGFloat { height * style.lines }

    /// Distances at the standard size.
    func paragraph(height: CGFloat? = nil, first: CGFloat = 0, indent: CGFloat = 0, tail: CGFloat = 0, before: CGFloat = 0, after: CGFloat = 0) -> NSParagraphStyle {
        let (style, height) = (NSMutableParagraphStyle(), height ?? line())
        (style.minimumLineHeight, style.maximumLineHeight) = (height * scale, height * scale)
        (style.firstLineHeadIndent, style.headIndent, style.tailIndent) = (first * scale, indent * scale, -tail * scale)
        (style.paragraphSpacingBefore, style.paragraphSpacing) = (before * scale, after * scale)
        return style
    }

    enum Trait { case bold, italic }

    static func adding(_ trait: Trait, to font: PlatformFont) -> PlatformFont {
        let old = font.fontDescriptor
        #if os(macOS)
        let traits = old.symbolicTraits.union(trait == .bold ? .bold : .italic)
        return PlatformFont(descriptor: old.withSymbolicTraits(traits), size: font.pointSize) ?? font
        #else
        let traits = old.symbolicTraits.union(trait == .bold ? .traitBold : .traitItalic)
        return old.withSymbolicTraits(traits).map { PlatformFont(descriptor: $0, size: font.pointSize) } ?? font
        #endif
    }
}

/// Gives Markdown its look. It only sets attributes; the text itself never changes.
struct MarkdownStyle {
    nonisolated static let size: CGFloat = 16
    nonisolated static let widgetWidth: CGFloat = 29
    static let lineHeight: CGFloat = 26
    /// An empty line separates paragraphs; at full height it would leave a hole.
    static let gap: CGFloat = 14

    var look = MarkdownLook.standard
    /// The note has recordings, so the times in it lead to them. Elsewhere "**10:00**" is only a time.
    var hasSound = false
    /// Pictures are not drawn wider than the text.
    var width = CGFloat.infinity
    /// Wider tables wrap the text of their cells.
    var tableWidth = CGFloat.infinity
    var picture: (LinkTarget) -> PlatformImage? = { _ in nil }

    private static func pattern(_ source: String) -> NSRegularExpression {
        do { return try NSRegularExpression(pattern: source) } catch { fatalError("invalid pattern \(source): \(error)") }
    }
    private static let heading = pattern(#"^(#{1,6})[ \t]+"#)
    private static let task = pattern(#"^([ \t]*)[-*+] \[([ xX/-])\] "#)
    private static let bullet = pattern(#"^([ \t]*)[-*+] "#)
    private static let number = pattern(#"^([ \t]*)\d+[.)] "#)
    private static let quote = pattern(#"^>[ \t]?(?:\[!\w+\][+-]?[ \t]?)?"#)
    private static let code = pattern(#"(`)[^`\n]+(`)"#)
    private static let bold = pattern(#"(\*\*|__)(?=\S)(.+?)(?<=\S)(\1)"#)
    private static let italic = pattern(#"(?<![\*\w])(\*)(?=[^\s\*])([^\*\n]+?)(?<=[^\s\*])(\*)(?!\*)|(?<![_\w])(_)(?=[^\s_])([^_\n]+?)(?<=[^\s_])(_)(?![_\w])"#)
    private static let strike = pattern(#"(~~)(?=\S)(.+?)(?<=\S)(~~)"#)
    private static let mark = pattern(#"(==)(?=\S)(.+?)(?<=\S)(==)"#)
    private static let wiki = pattern(#"(!?\[\[)([^\[\]|#\n]+)((?:#[^\[\]|\n]*)?)(\|)?([^\[\]\n]*)(\]\])"#)
    private static let inline = pattern(#"(!?\[)([^\[\]\n]*)(\]\()([^()\s]+)(\))"#)
    private static let tag = pattern(#"(?:^|(?<=[\s(]))#[\p{L}\p{N}_][\p{L}\p{N}_/-]*"#)
    private static let repeats = pattern(#"🔁\uFE0F? ?([\p{L}\p{N}](?:[\p{L}\p{N}, ]*[\p{L}\p{N}])?)"#)
    private static let field = pattern(#" ?([✅❌🛫⌛➕🆔])\uFE0F? ?([\p{L}\p{N}:-]+)"#)
    private static let date = pattern(#"(?:🕒 ?(\d{1,2}:\d{2}) ?)?📅 ?(\d{4})-(\d{2})-(\d{2})(?: 🕒 ?(\d{1,2}:\d{2}))?"#)
    private static let time = pattern(#"🕒 ?(\d{1,2}:\d{2})"#)
    private static let priority = pattern(#"[🔺⏫🔼🔽⏬]"#)
    /// "**0:07 · Me** ", the beginning of what somebody said.
    private static let moment = pattern(#"^\*\*(?:(\d{1,2}):)?(\d{1,2}):(\d{2})(?: · [^*\n]+)?\*\* "#)
    /// From the most important, in the order of the core.
    static let priorities = ["🔺", "⏫", "🔼", "🔽", "⏬"]
    static func priorityName(_ level: Int) -> String { [tr("Highest"), tr("High"), tr("Medium"), tr("Low"), tr("Lowest")][level] }

    /// `range` must cover whole lines. Returns the end of what was styled.
    func apply(to storage: NSTextStorage, in range: NSRange) {
        let text = storage.mutableString
        var fenced = range.location > 0 ? storage.attribute(.fence, at: range.location - 1, effectiveRange: nil) as? String : nil
        var (at, tables) = (range.location, [Int]())
        while at < NSMaxRange(range) {
            let line = text.lineRange(for: NSRange(location: at, length: 0))
            if fenced == nil, text.character(at: line.location) == TableParts.pipe { tables.append(line.location) }
            fenced = style(line, of: storage, text: text, fenced: fenced)
            at = NSMaxRange(line)
        }
        if !tables.isEmpty { self.tables(at: tables, in: storage) }
        // Emoji and other characters missing from the system font need their own font again.
        // The other things `fixAttributes` corrects do not occur here, and looking for them reads the whole note.
        #if os(macOS)
        storage.fixFontAttribute(in: range)
        #else
        storage.fixAttributes(in: range)
        #endif
    }

    /// For a line outside of code.
    func restyle(_ line: NSRange, of storage: NSTextStorage) { _ = style(line, of: storage, text: storage.mutableString, fenced: nil) }

    /// `fenced` is the language of the block that is open before the line. Returns the one that is open after it.
    private func style(_ line: NSRange, of storage: NSTextStorage, text: NSString, fenced: String?) -> String? {
        storage.setAttributes(look.base, range: line)
        let content = text.substring(with: line)
        let trimmed = content.drop { $0 == " " || $0 == "\t" }
        let isFence = trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~")
        if fenced != nil || isFence {
            // The fence lines are the padding of the block; their characters return with the caret.
            let style = look.paragraph(height: isFence ? 13 : look.line(22), first: MarkdownLook.blockInset, indent: MarkdownLook.blockInset, tail: MarkdownLook.blockInset)
            storage.addAttributes([.font: look.mono, .paragraphStyle: style, .block: Block.code.rawValue], range: line)
            if isFence {
                storage.addAttributes([.foregroundColor: Theme.secondary, .font: look.fence], range: line)
                let shown = content.trimmingCharacters(in: .newlines).utf16.count
                storage.addAttribute(.marker, value: true, range: NSRange(location: line.location, length: shown))
            } else if let fenced {
                for token in CodeColors.tokens(in: content, language: fenced) {
                    storage.addAttribute(.foregroundColor, value: Theme.code(token.kind), range: NSRange(location: line.location + token.range.location, length: token.range.length))
                }
            }
            let open = isFence ? fenced == nil ? CodeColors.name(after: String(trimmed)) : nil : fenced
            if let open { storage.addAttribute(.fence, value: open, range: line) }
            return open
        }
        if trimmed.allSatisfy(\.isNewline) {
            storage.addAttribute(.paragraphStyle, value: look.blank, range: line)
            return nil
        }
        func neighbour(_ location: Int) -> String {
            guard location >= 0, location < text.length else { return "" }
            return text.substring(with: text.lineRange(for: NSRange(location: location, length: 0)))
        }

        let local = NSRange(location: 0, length: line.length)
        func global(_ range: NSRange) -> NSRange { NSRange(location: range.location + line.location, length: range.length) }
        func first(_ pattern: NSRegularExpression) -> NSTextCheckingResult? {
            pattern.firstMatch(in: content, range: local)
        }
        func hide(_ range: NSRange) {
            guard range.location != NSNotFound, range.length > 0 else { return }
            storage.addAttributes([.marker: true, .foregroundColor: Theme.secondary], range: global(range))
        }

        let signs = trimmed.filter { !$0.isWhitespace }
        if signs.count >= 3, let sign = signs.first, "-*_".contains(sign), signs.allSatisfy({ $0 == sign }) {
            storage.addAttribute(.rule, value: true, range: line)
            hide(NSRange(location: 0, length: content.trimmingCharacters(in: .newlines).utf16.count))
            return nil
        }

        switch trimmed.first {
        case "#":
            if let found = first(Self.heading) {
                let level = found.range(at: 1).length
                let size: CGFloat = [22, 18, 16][min(level, 3) - 1]
                let next = neighbour(NSMaxRange(line))
                // At the end of the note the next line is about to be written, and should not move then.
                let isApart = !next.isEmpty && next.allSatisfy(\.isWhitespace)
                storage.addAttributes([
                    .heading: level, .font: look.heading(size), .kern: look.style.face == .mono ? 0 : -0.01 * size * look.scale,
                    .paragraphStyle: look.paragraph(height: look.line((level == 1 ? 30 : 24) * look.style.headings), before: Self.gap * look.style.paragraphs, after: isApart ? 0 : 7),
                ], range: line)
                hide(found.range)
            }
        case ">":
            if let found = first(Self.quote) {
                let style = look.paragraph(
                    height: look.line(24), first: MarkdownLook.blockInset, indent: MarkdownLook.blockInset, tail: MarkdownLook.blockInset,
                    before: neighbour(line.location - 1).hasPrefix(">") ? 0 : 13, after: neighbour(NSMaxRange(line)).hasPrefix(">") ? 0 : 13)
                storage.addAttributes([.block: Block.quote.rawValue, .paragraphStyle: style, .font: look.quote], range: line)
                hide(found.range)
            }
        case "-", "*", "+":
            if let found = first(Self.task) {
                let state = (content as NSString).substring(with: found.range(at: 2))
                let done = state == "x" || state == "X" || state == "-"
                if done {
                    let rest = NSRange(location: NSMaxRange(found.range), length: line.length - found.range.length)
                    storage.addAttribute(.foregroundColor, value: Theme.secondary, range: global(rest))
                }
                widget(done ? .done : .open, found, line: line, storage: storage)
                taskFields(content, line: line, storage: storage, hide: hide)
            } else if let found = first(Self.bullet) {
                widget(.bullet, found, line: line, storage: storage)
            }
        default:
            if let found = first(Self.number) {
                let width = (content as NSString).substring(with: found.range).size(withAttributes: [.font: look.digits]).width
                storage.addAttribute(.paragraphStyle, value: look.paragraph(indent: width / look.scale, before: 1, after: 1), range: line)
                storage.addAttribute(.font, value: look.digits, range: global(found.range))
            }
        }
        inlineStyles(content, line: line, storage: storage, hide: hide)
        return nil
    }

    private func widget(_ kind: Widget, _ found: NSTextCheckingResult, line: NSRange, storage: NSTextStorage) {
        let lead = found.range(at: 1)
        let start = line.location + NSMaxRange(lead)
        let marker = NSRange(location: start, length: found.range.length - lead.length)
        let indent = CGFloat(lead.length) * 4.5 + Self.widgetWidth
        let air: CGFloat = kind == .bullet ? 1 : 3
        storage.addAttribute(.paragraphStyle, value: look.paragraph(indent: indent, before: air, after: air), range: line)
        storage.addAttributes([.widget: kind.rawValue, .foregroundColor: Theme.secondary], range: marker)
    }

    /// The less important fields of the Tasks and Planner plugins.
    private func taskFields(_ content: String, line: NSRange, storage: NSTextStorage, hide: (NSRange) -> Void) {
        let ns = content as NSString
        let whole = NSRange(location: 0, length: ns.length)
        func show(_ label: FieldLabel, _ range: NSRange, _ color: PlatformColor) {
            storage.addAttributes([.date: label, .foregroundColor: color], range: NSRange(location: line.location + range.location, length: range.length))
        }
        for found in Self.priority.matches(in: content, range: whole) {
            guard let level = Self.priorities.firstIndex(of: ns.substring(with: found.range)) else { continue }
            show(FieldLabel(symbol: level < 2 ? "flag.fill" : "flag", text: Self.priorityName(level), quiet: level > 1), found.range, level < 2 ? Theme.accent : Theme.secondary)
        }
        // A time next to a date becomes part of its label later.
        for found in Self.time.matches(in: content, range: whole) {
            show(FieldLabel(symbol: "clock", text: ns.substring(with: found.range(at: 1))), found.range, Theme.accent)
        }
        for found in Self.field.matches(in: content, range: NSRange(location: 0, length: ns.length)) {
            let value = ns.substring(with: found.range(at: 2))
            let parts = value.split(separator: "-").map(String.init)
            let day = parts.count == 3 ? Self.dateLabel(year: parts[0], month: parts[1], day: parts[2], time: nil) : nil
            let label: FieldLabel? = switch ns.substring(with: found.range(at: 1)) {
            case "✅": day.map { FieldLabel(symbol: "checkmark", text: $0, quiet: true) }
            case "❌": day.map { FieldLabel(symbol: "xmark", text: $0, quiet: true) }
            case "🛫": day.map { FieldLabel(symbol: "airplane.departure", text: $0, quiet: true) }
            case "⌛": FieldLabel(symbol: "hourglass", text: value, quiet: true)
            default: nil
            }
            guard let label else {
                // The day a task was written and its number are for programs.
                if "➕🆔".contains(ns.substring(with: found.range(at: 1))) {
                    hide(found.range)
                    storage.addAttribute(.marker, value: false, range: NSRange(location: line.location + found.range.location, length: found.range.length))
                }
                continue
            }
            let start = found.range(at: 1).location
            storage.addAttributes([.date: label, .foregroundColor: Theme.secondary],
                                  range: NSRange(location: line.location + start, length: NSMaxRange(found.range) - start))
        }
    }

    private func inlineStyles(_ content: String, line: NSRange, storage: NSTextStorage, hide: (NSRange) -> Void) {
        let local = NSRange(location: 0, length: line.length)
        var code: [NSRange] = []
        func global(_ range: NSRange) -> NSRange { NSRange(location: range.location + line.location, length: range.length) }
        func all(_ pattern: NSRegularExpression, when hint: String) -> [NSTextCheckingResult] {
            guard content.contains(hint) else { return [] }
            return pattern.matches(in: content, range: local)
                .filter { found in !code.contains { NSIntersectionRange($0, found.range).length > 0 } }
        }
        func trait(_ trait: MarkdownLook.Trait, _ range: NSRange) {
            storage.enumerateAttribute(.font, in: global(range)) { value, part, _ in
                guard let font = value as? PlatformFont else { return }
                storage.addAttribute(.font, value: MarkdownLook.adding(trait, to: font), range: part)
            }
        }

        for found in all(Self.code, when: "`") {
            code.append(found.range)
            storage.addAttributes([.font: look.mono, .pill: Theme.selection], range: global(found.range))
            hide(found.range(at: 1))
            hide(found.range(at: 2))
        }
        for found in all(Self.bold, when: hint(content, "**", "__")) {
            trait(.bold, found.range(at: 2))
            hide(found.range(at: 1))
            hide(found.range(at: 3))
        }
        if hasSound, content.hasPrefix("**"), let found = Self.moment.firstMatch(in: content, range: local) {
            let parts = (1...3).map { index in found.range(at: index).location == NSNotFound ? 0 : Double((content as NSString).substring(with: found.range(at: index))) ?? 0 }
            let target = LinkTarget(name: "", wiki: true, moment: parts[0] * 3600 + parts[1] * 60 + parts[2])
            storage.addAttributes([.target: target, .foregroundColor: Theme.accent], range: global(NSRange(location: 2, length: found.range.length - 5)))
        }
        for found in all(Self.italic, when: hint(content, "*", "_")) {
            let shift = found.range(at: 1).location == NSNotFound ? 3 : 0
            trait(.italic, found.range(at: 2 + shift))
            hide(found.range(at: 1 + shift))
            hide(found.range(at: 3 + shift))
        }
        for found in all(Self.strike, when: "~~") {
            storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: global(found.range(at: 2)))
            hide(found.range(at: 1))
            hide(found.range(at: 3))
        }
        for found in all(Self.mark, when: "==") {
            storage.addAttribute(.pill, value: Theme.added, range: global(found.range(at: 2)))
            hide(found.range(at: 1))
            hide(found.range(at: 3))
        }
        for found in all(Self.tag, when: "#") { storage.addAttribute(.foregroundColor, value: Theme.secondary, range: global(found.range)) }
        let ns = content as NSString
        for found in all(Self.date, when: "📅") {
            let part = { (index: Int) in found.range(at: index).location == NSNotFound ? nil : ns.substring(with: found.range(at: index)) }
            storage.addAttribute(.foregroundColor, value: Theme.accent, range: global(found.range))
            if let label = Self.dateLabel(year: part(2), month: part(3), day: part(4), time: part(5) ?? part(1)) {
                let rings = (part(5) ?? part(1)) != nil && Reminders.areOn && !ns.contains("[x]")
                storage.addAttribute(.date, value: FieldLabel(symbol: rings ? "bell" : "calendar", text: label), range: global(found.range))
            }
        }
        for found in all(Self.repeats, when: "🔁") {
            storage.addAttribute(.foregroundColor, value: Theme.accent, range: global(found.range))
            storage.addAttribute(.date, value: FieldLabel(symbol: "repeat", text: ns.substring(with: found.range(at: 1))), range: global(found.range))
        }
        for found in all(Self.wiki, when: "[[") {
            let target = LinkTarget(name: ns.substring(with: found.range(at: 2)).trimmingCharacters(in: .whitespaces), wiki: true)
            link(target, found, embed: ns.substring(with: found.range(at: 1)).hasPrefix("!"), content: ns, line: line, storage: storage)
            hide(found.range(at: 1))
            if found.range(at: 4).location != NSNotFound {
                for part in 2...4 { hide(found.range(at: part)) }
            }
            hide(found.range(at: 6))
        }
        for found in all(Self.inline, when: "](") {
            let address = ns.substring(with: found.range(at: 4))
            let target = LinkTarget(name: address.removingPercentEncoding ?? address, wiki: false)
            link(target, found, embed: ns.substring(with: found.range(at: 1)).hasPrefix("!"), content: ns, line: line, storage: storage)
            for part in [1, 3, 4, 5] { hide(found.range(at: part)) }
        }
    }

    /// The first hint the text contains, or the first one so that the caller's check fails.
    private func hint(_ content: String, _ hints: String...) -> String { hints.first(where: content.contains) ?? hints[0] }

    private func link(_ target: LinkTarget, _ found: NSTextCheckingResult, embed: Bool, content: NSString, line: NSRange, storage: NSTextStorage) {
        let range = NSRange(location: found.range.location + line.location, length: found.range.length)
        storage.addAttributes([.target: target, .foregroundColor: Theme.accent], range: range)
        if let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? PlatformFont, font.pointSize <= look.size {
            storage.addAttribute(.font, value: PlatformFont.systemFont(ofSize: font.pointSize, weight: .medium), range: range)
        }
        if embed, target.isSound {
            let name = ((target.name as NSString).lastPathComponent as NSString).deletingPathExtension
            return storage.addAttribute(.date, value: FieldLabel(symbol: "play.fill", text: name), range: range)
        }
        guard embed, let image = picture(target) else { return }
        // The picture is drawn in the space below the line it is named on.
        storage.addAttributes([.picture: image, .paragraphStyle: look.paragraph(after: (Self.pictureSize(image, width: width).height + 14) / look.scale)], range: line)
        if content.trimmingCharacters(in: .whitespacesAndNewlines) == content.substring(with: found.range) {
            storage.addAttribute(.marker, value: true, range: range)
        }
    }

    /// "today 15:00", "Friday" or "12 Jan"; nil when the date does not exist.
    static func dateLabel(year: String?, month: String?, day: String?, time: String?, now: Date = .now, language: Language = .current) -> String? {
        let calendar = Calendar(identifier: .gregorian)
        let parts = DateComponents(year: year.flatMap(Int.init), month: month.flatMap(Int.init), day: day.flatMap(Int.init))
        guard parts.isValidDate(in: calendar), let date = calendar.date(from: parts) else { return nil }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: date).day ?? 0
        let locale = language.locale
        let name = switch days {
        case -1: tr("yesterday", in: language)
        case 0: tr("today", in: language)
        case 1: tr("tomorrow", in: language)
        case 2...6: date.formatted(.dateTime.weekday(.wide).locale(locale))
        default: calendar.isDate(date, equalTo: now, toGranularity: .year)
            ? date.formatted(.dateTime.day().month(.abbreviated).locale(locale))
            : date.formatted(.dateTime.day().month(.abbreviated).year().locale(locale))
        }
        return [name, time].compactMap(\.self).joined(separator: " ")
    }

    nonisolated static func pictureSize(_ image: PlatformImage, width: CGFloat = .infinity) -> CGSize {
        let scale = min(1, min(width, 580) / max(image.size.width, 1), 460 / max(image.size.height, 1))
        return CGSize(width: image.size.width * scale, height: image.size.height * scale)
    }
}

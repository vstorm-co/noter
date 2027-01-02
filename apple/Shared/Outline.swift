import SwiftUI

/// A heading of the open note.
struct Heading: Identifiable, Equatable {
    /// Where its line starts.
    let id: Int
    let level: Int
    let title: String
}

/// The headings of a note, and sections that are folded. Folding is only how the note is shown: its text never changes.
extension MarkdownEngine {
    func headings() -> [Heading] {
        var found: [Heading] = []
        storage.enumerateAttribute(.heading, in: NSRange(location: 0, length: storage.length)) { value, part, _ in
            guard let level = value as? Int else { return }
            // Two headings of one level, one under the other, are one run.
            var at = part.location
            while at < NSMaxRange(part) {
                let line = storage.mutableString.lineRange(for: NSRange(location: at, length: 0))
                var title = ""
                storage.enumerateAttribute(.marker, in: line) { sign, text, _ in if sign == nil { title += storage.mutableString.substring(with: text) } }
                title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty { found.append(Heading(id: line.location, level: level, title: title)) }
                at = NSMaxRange(line)
            }
        }
        return found
    }

    private func level(at location: Int) -> Int? {
        location < storage.length ? storage.attribute(.heading, at: location, effectiveRange: nil) as? Int : nil
    }

    /// What folding hides: from the end of the heading to the end of its section. The last line break stays, so what follows
    /// begins on a line of its own. Nil when the line is not a heading or has nothing below it.
    func section(at location: Int) -> NSRange? {
        guard location < storage.length else { return nil }
        let text = storage.mutableString
        let line = text.lineRange(for: NSRange(location: location, length: 0))
        guard let level = level(at: line.location), NSMaxRange(line) < text.length else { return nil }
        var end = text.length
        storage.enumerateAttribute(.heading, in: NSRange(location: NSMaxRange(line), length: text.length - NSMaxRange(line))) { value, part, stop in
            guard let other = value as? Int, other <= level else { return }
            end = part.location
            stop.pointee = true
        }
        let body = NSRange(location: NSMaxRange(line), length: end - NSMaxRange(line))
        guard text.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, range: body).location != NSNotFound else { return nil }
        if text.character(at: end - 1) == 10 { end -= 1 }
        return NSRange(location: NSMaxRange(line) - 1, length: end - NSMaxRange(line) + 1)
    }

    /// The folded part behind this heading.
    func fold(behind location: Int) -> NSRange? {
        guard !layout.folds.isEmpty, location < storage.length else { return nil }
        let end = NSMaxRange(storage.mutableString.lineRange(for: NSRange(location: location, length: 0))) - 1
        return layout.folds.first { $0.location == end }
    }

    func toggleFold(at location: Int) {
        if let fold = fold(behind: location) { unfold(fold) } else { self.fold(at: location) }
    }

    func fold(at location: Int) {
        guard let section = section(at: location) else { return }
        // Sections inside are folded with it.
        set(folds: layout.folds.filter { NSIntersectionRange($0, section).length == 0 } + [section])
    }

    func unfold(_ range: NSRange) { set(folds: layout.folds.filter { $0 != range }) }

    /// Shows the place, wherever it is hidden.
    func reveal(_ location: Int) { if let fold = layout.fold(around: location) { unfold(fold) } }

    /// Folds every section of the highest level that occurs more than once, or the only one there is.
    func foldAll() {
        let all = headings()
        guard let top = all.map(\.level).min() else { return }
        let level = all.count { $0.level == top } > 1 ? top : all.map(\.level).filter { $0 > top }.min() ?? top
        set(folds: all.filter { $0.level == level }.compactMap { section(at: $0.id) })
    }

    func unfoldAll() { set(folds: []) }

    func set(folds: [NSRange]) {
        let (old, new) = (layout.folds, folds.sorted { $0.location < $1.location })
        guard old != new else { return }
        layout.folds = new
        let whole = NSRange(location: 0, length: storage.length)
        for range in old.filter({ !new.contains($0) }) + new.filter({ !old.contains($0) }) {
            // The line of the heading and the break after the section are laid out again too.
            let lines = NSIntersectionRange(storage.mutableString.lineRange(for: NSIntersectionRange(range, whole)), whole)
            guard lines.length > 0 else { continue }
            layout.invalidateGlyphs(forCharacterRange: lines, changeInLength: 0, actualCharacterRange: nil)
            layout.invalidateLayout(forCharacterRange: lines, actualCharacterRange: nil)
        }
        onRestyle()
        onMark()
    }

    // MARK: While the text changes

    /// Whether an edit may go on. One that would change hidden text at an edge, such as Delete in front of the next heading,
    /// only opens the section, so nothing is lost unseen. A selection over the whole section takes it along.
    func allowsEdit(of range: NSRange, with text: String) -> Bool {
        guard let fold = layout.folds.first(where: { range.location <= NSMaxRange($0) && NSMaxRange(range) >= $0.location }) else { return true }
        if range.length == 0 {
            guard range.location == fold.location else { unfold(fold); return true }
            if text.contains("\n") { unfold(fold) }
            return true
        }
        if NSMaxRange(range) == fold.location || range.location <= fold.location && NSMaxRange(range) >= NSMaxRange(fold) { return true }
        unfold(fold)
        return false
    }

    /// Moves folded parts along with the text around them. One that was changed itself, or has lost its heading, opens.
    func moveFolds(edited: NSRange, delta: Int) {
        guard !layout.folds.isEmpty else { return }
        let old = NSRange(location: edited.location, length: edited.length - delta)
        let added = storage.mutableString.substring(with: edited)
        // Writing at the end of a heading. The system often counts the line break after it as edited too.
        func isHeadingEnd(_ fold: NSRange) -> Bool {
            NSMaxRange(old) == fold.location && !added.contains("\n") || NSMaxRange(old) == fold.location + 1 && added.hasSuffix("\n") && !added.dropLast().contains("\n")
        }
        let kept: [NSRange] = layout.folds.compactMap { fold in
            if old.location > NSMaxRange(fold) { return fold }
            if NSMaxRange(old) < fold.location || isHeadingEnd(fold) { return NSRange(location: fold.location + delta, length: fold.length) }
            return nil
        }
        .filter { level(at: max($0.location - 1, 0)) != nil && storage.mutableString.character(at: $0.location) == 10 }
        guard kept.count < layout.folds.count else { return layout.folds = kept }
        layout.folds = kept
        // The layout cannot be changed in the middle of an edit.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let whole = NSRange(location: 0, length: storage.length)
            layout.invalidateGlyphs(forCharacterRange: whole, changeInLength: 0, actualCharacterRange: nil)
            layout.invalidateLayout(forCharacterRange: whole, actualCharacterRange: nil)
            onRestyle()
            onMark()
        }
    }

    /// The lines of folded headings, to fold them again when the whole text was replaced.
    var foldedLines: Set<String> {
        Set(layout.folds.map { storage.mutableString.substring(with: storage.mutableString.lineRange(for: NSRange(location: $0.location, length: 0))) })
    }

    func fold(lines: Set<String>) {
        guard !lines.isEmpty else { return }
        for heading in headings().reversed() where lines.contains(storage.mutableString.substring(with: storage.mutableString.lineRange(for: NSRange(location: heading.id, length: 0)))) { fold(at: heading.id) }
    }

    // MARK: The caret

    /// The caret cannot stand in hidden text. What was found there is shown instead.
    func outsideFolds(from old: NSRange, to new: NSRange, byKey: Bool) -> NSRange {
        guard !layout.folds.isEmpty else { return new }
        func inside(_ at: Int) -> NSRange? { layout.folds.first { at > $0.location && at <= NSMaxRange($0) } }
        guard new.length > 0 else {
            guard let fold = inside(new.location) else { return new }
            let after = NSMaxRange(fold) + 1
            return NSRange(location: byKey && old == NSRange(location: fold.location, length: 0) && after <= storage.length ? after : fold.location, length: 0)
        }
        if let fold = layout.fold(around: new.location), NSMaxRange(new) <= NSMaxRange(fold), new != fold {
            unfold(fold)
            return new
        }
        let start = inside(new.location)?.location ?? new.location
        let end = inside(NSMaxRange(new))?.location ?? NSMaxRange(new)
        return NSRange(location: start, length: max(end - start, 0))
    }
}

nonisolated extension MarkdownLayoutManager {
    func fold(around location: Int) -> NSRange? { folds.first { NSLocationInRange(location, $0) } }

    private static let dots = CGSize(width: 26, height: 16)

    /// The sign after a folded heading that stands for the hidden text.
    func dotsRect(of fold: NSRange) -> CGRect {
        let glyph = glyphIndexForCharacter(at: max(fold.location - 1, 0))
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let end = boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainers[0]).maxX
        let size = CGSize(width: Self.dots.width * scale, height: Self.dots.height * scale)
        let middle = line.minY + location(forGlyphAt: glyph).y - 6 * scale
        return CGRect(x: min(end + 9 * scale, textContainers[0].size.width - size.width), y: middle - size.height / 2, width: size.width, height: size.height)
    }

    /// The arrow beside a heading: before the text on the Mac, after it on the iPhone, where no pointer can bring it up.
    func arrowRect(at location: Int) -> CGRect {
        let glyph = glyphIndexForCharacter(at: location)
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let middle = line.minY + self.location(forGlyphAt: glyph).y - 6 * scale
        #if os(macOS)
        return CGRect(x: -17, y: middle - 9, width: 16, height: 18)
        #else
        return CGRect(x: textContainers[0].size.width + 2, y: middle - 9, width: 16, height: 18)
        #endif
    }

    /// Headings that can be folded, for the iPhone, which always shows their arrows.
    func arrows(in characters: NSRange) -> [Int] {
        guard let storage = textStorage else { return [] }
        var found: [Int] = []
        enumerate(.heading, in: characters) { _, part in
            var at = part.location
            while at < NSMaxRange(part) {
                let line = storage.mutableString.lineRange(for: NSRange(location: at, length: 0))
                if hasSection(line, level: storage.attribute(.heading, at: at, effectiveRange: nil) as? Int ?? 1) { found.append(line.location) }
                at = NSMaxRange(line)
            }
        }
        return found
    }

    /// Whether something stands between this heading and the next one of its level or a higher one.
    private func hasSection(_ line: NSRange, level: Int) -> Bool {
        guard let storage = textStorage else { return false }
        var at = NSMaxRange(line)
        while at < storage.length {
            let next = storage.mutableString.lineRange(for: NSRange(location: at, length: 0))
            if let other = storage.attribute(.heading, at: at, effectiveRange: nil) as? Int { return other > level }
            if storage.mutableString.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, range: next).location != NSNotFound { return true }
            at = NSMaxRange(next)
        }
        return false
    }

    func drawFolds(in characters: NSRange, at origin: CGPoint, arrows: [Int]) {
        for heading in arrows {
            let end = (textStorage?.mutableString.lineRange(for: NSRange(location: heading, length: 0))).map { NSMaxRange($0) - 1 }
            let folded = folds.contains { $0.location == end }
            guard let icon = PlatformImage.symbol(folded ? "chevron.right" : "chevron.down", size: 10, color: Theme.secondary) else { continue }
            let rect = arrowRect(at: heading).offsetBy(dx: origin.x, dy: origin.y)
            icon.draw(in: CGRect(x: rect.midX - icon.size.width / 2, y: rect.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height), corner: 0)
        }
        for fold in folds where fold.location > 0 && NSLocationInRange(fold.location - 1, characters) {
            let rect = dotsRect(of: fold).offsetBy(dx: origin.x, dy: origin.y)
            Theme.selection.setFill()
            PlatformPath.rounded(rect, rect.height / 2).fill()
            Theme.secondary.setFill()
            for i in -1...1 { PlatformPath(ovalIn: CGRect(x: rect.midX + CGFloat(i) * 6 * scale - 1.5 * scale, y: rect.midY - 1.5 * scale, width: 3 * scale, height: 3 * scale)).fill() }
        }
    }
}

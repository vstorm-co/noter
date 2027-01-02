import SwiftUI

/// Styles a note while it is written and hides Markdown signs away from the caret. The editors of both apps stand on it.
final class MarkdownEngine: NSObject, @preconcurrency NSLayoutManagerDelegate, @preconcurrency NSTextStorageDelegate {
    let storage = NSTextStorage()
    let layout = MarkdownLayoutManager()
    let container: NSTextContainer
    private(set) var look = MarkdownLook.standard
    /// While the whole text is being put in, and not written.
    var replacing = false
    private var hasSound = false
    private var width = CGFloat.infinity
    private var tableWidth: CGFloat
    /// Lines that are new while a list gets new numbers. Everything else keeps its look.
    var renumbered: () -> [NSRange]? = { nil }
    var picture: (LinkTarget, @escaping @MainActor () -> Void) -> PlatformImage? = { _, _ in nil }
    /// The height of the text may have changed without an edit.
    var onRestyle: () -> Void = {}
    /// Only what is drawn behind the lines changed. It is wider than they are, so the view has to draw itself again.
    var onMark: () -> Void = {}

    init(width: CGFloat) {
        container = NSTextContainer(size: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        tableWidth = width
        super.init()
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        storage.delegate = self
        layout.delegate = self
        layout.allowsNonContiguousLayout = true
    }

    func forgetCaret() {
        layout.active = NSRange(location: NSNotFound, length: 0)
        layout.revealedWidget = nil
    }

    func set(look: MarkdownLook) {
        (self.look, layout.scale) = (look, look.scale)
        guard storage.length > 0 else { return }
        storage.beginEditing()
        style.apply(to: storage, in: NSRange(location: 0, length: storage.length))
        storage.endEditing()
    }

    /// Called before a note is put in.
    func prepare(for text: String) {
        hasSound = text.contains(".m4a]]")
        layout.spoken = nil
        fading?.cancel()
        layout.fresh = ([], 0)
        layout.folds = []
    }

    // MARK: Writing of others

    private var fading: Task<Void, Never>?

    /// Lines of `new` that are not in `old`, joined when they touch. Beyond this many lines the comparison would be felt.
    static func freshLines(in new: String, since old: String, limit: Int = 4_000) -> [NSRange] {
        let (before, after) = (old.components(separatedBy: "\n"), new.components(separatedBy: "\n"))
        guard before.count <= limit, after.count <= limit else { return [] }
        let added = Set(after.difference(from: before).insertions.map { change in if case .insert(let at, _, _) = change { at } else { -1 } })
        var (ranges, at) = ([NSRange](), 0)
        for (index, line) in after.enumerated() {
            let length = line.utf16.count
            // An empty line shows nothing by itself.
            if added.contains(index), length > 0 {
                if let last = ranges.last, NSMaxRange(last) + 1 >= at { ranges[ranges.count - 1].length = at + length - last.location } else { ranges.append(NSRange(location: at, length: length)) }
            }
            at += length + 1
        }
        return ranges
    }

    /// Shows what an agent or another device changed in the open note, and lets it fade.
    func showFresh(since old: String) {
        let lines = Self.freshLines(in: storage.string, since: old)
        guard !lines.isEmpty else { return }
        layout.fresh = (lines, 1)
        onMark()
        fading = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            for step in (0..<20).reversed() {
                guard !Task.isCancelled, let self else { return }
                layout.fresh.strength = CGFloat(step) / 20
                onMark()
                try? await Task.sleep(for: .milliseconds(40))
            }
            if !Task.isCancelled { self?.layout.fresh = ([], 0) }
        }
    }


    // MARK: Recordings

    /// What a click on this character opens. A time leads into the recording above it.
    func target(at index: Int) -> LinkTarget? {
        guard let found = storage.attribute(.target, at: index, effectiveRange: nil) as? LinkTarget, let moment = found.moment else {
            return storage.attribute(.target, at: index, effectiveRange: nil) as? LinkTarget
        }
        var recording: LinkTarget?
        storage.enumerateAttribute(.target, in: NSRange(location: 0, length: index), options: .reverse) { value, _, stop in
            guard let target = value as? LinkTarget, target.isSound else { return }
            recording = LinkTarget(name: target.name, wiki: target.wiki, moment: moment)
            stop.pointee = true
        }
        return recording
    }

    /// Marks what is being said at this time of a recording; nil marks nothing. Returns the paragraph when it is a new one.
    @discardableResult
    func follow(_ recording: String?, at time: TimeInterval = 0) -> NSRange? {
        var spoken: NSRange?
        if let recording {
            var inside = false
            storage.enumerateAttribute(.target, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                guard let target = value as? LinkTarget else { return }
                if target.isSound {
                    if inside { stop.pointee = true }
                    inside = (target.name as NSString).lastPathComponent == recording
                } else if inside, let moment = target.moment {
                    if moment <= time { spoken = range } else { stop.pointee = true }
                }
            }
        }
        let paragraph = spoken.map { storage.mutableString.lineRange(for: $0) }
        guard paragraph != layout.spoken else { return nil }
        layout.spoken = paragraph
        onMark()
        return paragraph
    }

    // MARK: Styling

    private var style: MarkdownStyle {
        MarkdownStyle(look: look, hasSound: hasSound, width: width, tableWidth: tableWidth) { [weak self] target in
            guard let self else { return nil }
            return picture(target) { [weak self] in self?.restyleLines(naming: target) }
        }
    }

    func textStorage(_ storage: NSTextStorage, didProcessEditing edited: PlatformTextEdits, range: NSRange, changeInLength delta: Int) {
        guard edited.contains(.editedCharacters) else { return }
        // The marked lines have moved.
        if !layout.fresh.lines.isEmpty { layout.fresh = ([], 0) }
        let text = storage.mutableString
        defer { moveFolds(edited: range, delta: delta) }
        guard text.length > 0 else { return }
        if let moved = renumbered() { return moved.forEach { style.apply(to: storage, in: $0) } }
        // Blocks and headings also depend on the line before and after them.
        var lines = text.lineRange(for: range)
        if lines.location > 0 { lines = NSUnionRange(lines, text.lineRange(for: NSRange(location: lines.location - 1, length: 0))) }
        if NSMaxRange(lines) < text.length { lines = NSUnionRange(lines, text.lineRange(for: NSRange(location: NSMaxRange(lines), length: 0))) }
        let whole = NSRange(location: 0, length: text.length)
        // A changed fence decides how everything below it looks.
        let after = NSMaxRange(lines)
        let before = after < text.length ? fence(before: after, in: text) : nil
        style.apply(to: storage, in: lines)
        // The line being written has its full height from the start, so the first letter does not move anything.
        if NSMaxRange(range) < text.length {
            let line = text.lineRange(for: NSRange(location: NSMaxRange(range), length: 0))
            if line.length == 1, storage.attribute(.block, at: line.location, effectiveRange: nil) == nil, !replacing {
                storage.addAttribute(.paragraphStyle, value: look.plain, range: line)
            }
        }
        let now = storage.attribute(.fence, at: NSMaxRange(lines) - 1, effectiveRange: nil) as? String
        if let before, before.open != (now != nil) || before.language != nil && before.language != now {
            style.apply(to: storage, in: NSRange(location: after, length: whole.length - after))
        }
    }

    /// How the first line after the edit was styled, before this edit.
    ///
    /// When that line closes a block, the language is not known, and nothing below depends on it.
    private func fence(before location: Int, in text: NSString) -> (open: Bool, language: String?) {
        let line = text.lineRange(for: NSRange(location: location, length: 0))
        let content = text.substring(with: line).drop { $0 == " " || $0 == "\t" }
        let language = storage.attribute(.fence, at: line.location, effectiveRange: nil) as? String
        return content.hasPrefix("```") || content.hasPrefix("~~~") ? (language == nil, nil) : (language != nil, language)
    }

    /// Gives pictures the room they need when the text is this wide.
    func fitPictures(in width: CGFloat) {
        guard self.width != width else { return }
        self.width = width
        restyleLines(with: .picture) { _ in true }
    }

    /// Tables have to be laid out again when the page is wider or narrower.
    func fitTables() {
        guard abs(container.size.width - tableWidth) > 0.5, container.size.width > 0 else { return }
        tableWidth = container.size.width
        restyleLines(with: .table) { _ in true }
    }

    private func restyleLines(naming target: LinkTarget) {
        restyleLines(with: .target) { ($0 as? LinkTarget)?.name == target.name }
    }

    private func restyleLines(with name: NSAttributedString.Key, where isAffected: (Any) -> Bool) {
        var lines: [NSRange] = []
        let text = storage.mutableString
        storage.enumerateAttribute(name, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let value, isAffected(value) else { return }
            let line = text.lineRange(for: range)
            // Rows of a table are measured together.
            if let last = lines.last, NSMaxRange(last) >= line.location { lines[lines.count - 1] = NSUnionRange(last, line) } else { lines.append(line) }
        }
        guard !lines.isEmpty else { return }
        storage.beginEditing()
        lines.forEach { style.apply(to: storage, in: $0) }
        storage.endEditing()
        onRestyle()
    }

    // MARK: Hidden markers

    /// Shows the markers of the paragraph with the caret and hides the previous one's.
    /// Returns whether anything has to be drawn again.
    func updateActive(caret: NSRange, focused: Bool) -> Bool {
        let text = storage.mutableString
        let next = focused ? text.lineRange(for: caret) : NSRange(location: NSNotFound, length: 0)
        var widget: NSRange?
        if focused, caret.length == 0, caret.location > 0, caret.location < storage.length {
            var range = NSRange()
            let here = storage.attribute(.widget, at: caret.location, longestEffectiveRange: &range, in: next)
            if here != nil, caret.location > range.location { widget = range }
        }
        guard next != layout.active || widget != layout.revealedWidget else { return false }
        let previous = layout.active
        layout.active = next
        layout.revealedWidget = widget
        for range in [previous, next] where range.location != NSNotFound {
            let valid = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
            guard valid.length > 0 else { continue }
            layout.invalidateGlyphs(forCharacterRange: valid, changeInLength: 0, actualCharacterRange: nil)
            layout.invalidateLayout(forCharacterRange: valid, actualCharacterRange: nil)
        }
        return true
    }

    func layoutManager(_ manager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>, properties: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes: UnsafePointer<Int>, font: PlatformFont, forGlyphRange range: NSRange) -> Int {
        let showsSigns = look.style.showsSigns
        var changed = false
        var result = Array(UnsafeBufferPointer(start: properties, count: range.length))
        // Most text has none of these attributes, and asking for each character is felt in long lists.
        var plainUntil = 0
        for i in 0..<range.length where characterIndexes[i] >= plainUntil {
            let at = characterIndexes[i]
            var (widget, date, marker, table) = (NSRange(), NSRange(), NSRange(), NSRange())
            let row = storage.attribute(.table, at: at, effectiveRange: &table) as? TableRow
            if let row, let sign = tableSign(at, in: row) {
                result[i] = sign == at ? .controlCharacter : .null
                changed = true
                continue
            }
            let isWidget = storage.attribute(.widget, at: at, effectiveRange: &widget) != nil
            let label = storage.attribute(.date, at: at, effectiveRange: &date) as? FieldLabel
            let isDate = label != nil
            let sign = storage.attribute(.marker, at: at, effectiveRange: &marker) as? Bool
            let isMarker = sign != nil && !(sign == true && showsSigns)
            if isWidget {
                guard layout.revealedWidget?.contains(at) != true else { continue }
                let isFirst = at == widget.location || storage.attribute(.widget, at: at - 1, effectiveRange: nil) == nil
                result[i] = isFirst ? .controlCharacter : .null
                changed = true
            } else if !isDate, !isMarker {
                if row == nil { plainUntil = min(NSMaxRange(widget), NSMaxRange(date), NSMaxRange(marker), NSMaxRange(table)) }
            } else if layout.active.location != NSNotFound, layout.active.contains(at) {
                continue
            } else if isDate {
                // The emoji has a font of its own, so one label can cover several ranges.
                let isFirst = at == date.location && (at == 0 || storage.attribute(.date, at: at - 1, effectiveRange: nil) as? FieldLabel != label)
                result[i] = isFirst ? .controlCharacter : .null
                changed = true
            } else {
                // A hidden character that opens a line has to stay in it, or the line loses its spacing.
                result[i] = startsLine(at) ? .controlCharacter : .null
                changed = true
            }
        }
        for fold in layout.folds where fold.location <= characterIndexes[range.length - 1] && NSMaxRange(fold) > characterIndexes[0] {
            for i in 0..<range.length where NSLocationInRange(characterIndexes[i], fold) { (result[i], changed) = (.null, true) }
        }
        guard changed else { return 0 }
        manager.setGlyphs(glyphs, properties: result, characterIndexes: characterIndexes, font: font, forGlyphRange: range)
        return range.length
    }

    // MARK: Tables

    /// The first of the hidden characters that `at` belongs to: a sign between cells, or a whole line that is drawn.
    private func tableSign(_ at: Int, in row: TableRow) -> Int? {
        let line = storage.mutableString.lineRange(for: NSRange(location: at, length: 0)).location
        if layout.isDrawn(row, at: at) { return storage.mutableString.character(at: at) == 10 ? nil : line }
        guard row.kind != .separator, !row.grid.wraps else { return nil }
        return row.parts.gaps.first { NSLocationInRange(at - line, $0) }.map { line + $0.location }
    }

    /// How far a hidden sign moves the text after it. Nil when the character is not such a sign.
    private func tableStop(at index: Int) -> CGFloat? {
        guard let row = storage.attribute(.table, at: index, effectiveRange: nil) as? TableRow, tableSign(index, in: row) == index else { return nil }
        guard !layout.isDrawn(row, at: index) else { return 0 }
        let line = storage.mutableString.lineRange(for: NSRange(location: index, length: 0)).location
        return row.parts.gaps.firstIndex { $0.location == index - line }.map { row.stop(after: $0, scale: look.scale) }
    }

    /// The line under the header has no height, so the caret goes past it.
    func pastSeparator(from old: NSRange, to new: NSRange) -> NSRange {
        guard new.length == 0, new.location < storage.length, new != old, let row = storage.attribute(.table, at: new.location, effectiveRange: nil) as? TableRow, row.kind == .separator,
              let table = TableEdit(in: storage, at: new.location) else { return new }
        return table.pastSeparator(down: old.location < new.location && table.hasRows).map { NSRange(location: $0, length: 0) } ?? new
    }

    private func startsLine(_ at: Int) -> Bool {
        at == 0 || storage.mutableString.character(at: at - 1) == 10
    }

    /// Hidden at the start of a line, with nothing drawn in its place.
    private func isHidden(_ at: Int) -> Bool {
        guard let sign = storage.attribute(.marker, at: at, effectiveRange: nil) as? Bool, !(sign && look.style.showsSigns) else { return false }
        return startsLine(at) && !layout.active.contains(at)
    }

    func layoutManager(_ manager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction, forControlCharacterAt index: Int) -> NSLayoutManager.ControlCharacterAction {
        let drawn = storage.attribute(.widget, at: index, effectiveRange: nil) ?? storage.attribute(.date, at: index, effectiveRange: nil)
        return drawn == nil && !isHidden(index) && tableStop(at: index) == nil ? action : .whitespace
    }

    func layoutManager(_ manager: NSLayoutManager, boundingBoxForControlGlyphAt glyph: Int, for container: NSTextContainer, proposedLineFragment proposed: CGRect, glyphPosition position: CGPoint, characterIndex index: Int) -> CGRect {
        let width = if let label = storage.attribute(.date, at: index, effectiveRange: nil) as? FieldLabel {
            MarkdownLayoutManager.dateWidth(label, scale: look.scale)
        } else if let stop = tableStop(at: index) {
            max(stop - position.x, 0)
        } else {
            storage.attribute(.widget, at: index, effectiveRange: nil) == nil ? 0 : MarkdownStyle.widgetWidth * look.scale
        }
        return CGRect(x: position.x, y: 0, width: width, height: proposed.height)
    }

    /// The system puts the extra height of a line above the text; half of it belongs below.
    func layoutManager(_ manager: NSLayoutManager, shouldSetLineFragmentRect rect: UnsafeMutablePointer<CGRect>, lineFragmentUsedRect used: UnsafeMutablePointer<CGRect>, baselineOffset: UnsafeMutablePointer<CGFloat>, in container: NSTextContainer, forGlyphRange glyphs: NSRange) -> Bool {
        let at = manager.characterIndexForGlyph(at: glyphs.location)
        guard at < storage.length, let font = storage.attribute(.font, at: at, effectiveRange: nil) as? PlatformFont,
              let style = storage.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle else { return false }
        if storage.attribute(.picture, at: at, effectiveRange: nil) != nil, isHidden(at) {
            // Only the picture shows, so its hidden name takes no room.
            rect.pointee.size.height -= style.minimumLineHeight - 1
            used.pointee.size.height = 1
            baselineOffset.pointee = 1
            return true
        }
        if let row = storage.attribute(.table, at: at, effectiveRange: nil) as? TableRow, layout.isDrawn(row, at: at) {
            let height = row.kind == .separator ? 1 : row.height + TableRow.padding * look.scale
            rect.pointee.size.height += height - style.minimumLineHeight
            used.pointee.size.height = rect.pointee.height
            baselineOffset.pointee = rect.pointee.height / 2
            return true
        }
        if storage.mutableString.character(at: at) == 10 {
            // The system puts the baseline of an empty line lower than that of a line with letters, and the caret would show it.
            baselineOffset.pointee = manager.middleBaseline(of: font, height: style.minimumLineHeight)
            return true
        }
        let extra = style.minimumLineHeight - (font.ascender - font.descender)
        guard extra > 0 else { return false }
        baselineOffset.pointee -= extra / 2
        return true
    }
}

import AppKit

/// Draws checkboxes, bullets, blocks and pictures over plain text.
nonisolated final class MarkdownLayoutManager: NSLayoutManager {
    /// Widgets whose characters are shown because the caret is inside them.
    var revealedWidget: NSRange?
    /// The paragraph with the caret, which shows its Markdown.
    var active = NSRange(location: NSNotFound, length: 0)

    override func drawBackground(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
        guard let storage = textStorage, let container = textContainers.first else { return }
        let characters = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        storage.enumerateAttribute(.block, in: characters) { value, part, _ in
            guard value != nil else { return }
            var run = NSRange()
            storage.attribute(.block, at: part.location, longestEffectiveRange: &run, in: NSRange(location: 0, length: storage.length))
            let area = blockRect(of: run, width: container.size.width).offsetBy(dx: origin.x, dy: origin.y)
            Theme.block.setFill()
            NSBezierPath(roundedRect: area, xRadius: 10, yRadius: 10).fill()
        }
        storage.enumerateAttribute(.pill, in: characters) { value, part, _ in
            guard let color = value as? NSColor else { return }
            let run = glyphRange(forCharacterRange: part, actualCharacterRange: nil)
            color.setFill()
            enumerateEnclosingRects(forGlyphRange: run, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
                let glyph = self.glyphIndex(for: NSPoint(x: rect.midX, y: rect.midY), in: container)
                let baseline = self.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + self.location(forGlyphAt: glyph).y
                let area = NSRect(x: rect.minX - 2, y: baseline - 16, width: rect.width + 4, height: 21).offsetBy(dx: origin.x, dy: origin.y)
                NSBezierPath(roundedRect: area, xRadius: 5, yRadius: 5).fill()
            }
        }
        super.drawBackground(forGlyphRange: glyphs, at: origin)
        storage.enumerateAttribute(.rule, in: characters) { value, part, _ in
            guard value != nil, active.location == NSNotFound || !active.contains(part.location) else { return }
            let line = lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: part.location), effectiveRange: nil)
            Theme.ring.withAlphaComponent(0.5).setFill()
            NSRect(x: origin.x, y: origin.y + line.midY.rounded(), width: container.size.width, height: 1).fill()
        }
        storage.enumerateAttribute(.picture, in: characters) { value, range, _ in
            guard let image = value as? NSImage else { return }
            let last = glyphIndexForCharacter(at: NSMaxRange(range) - 1)
            let used = lineFragmentUsedRect(forGlyphAt: last, effectiveRange: nil)
            let size = MarkdownStyle.pictureSize(image, width: container.size.width)
            let frame = NSRect(origin: NSPoint(x: origin.x, y: origin.y + used.maxY + 6), size: size)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: frame, xRadius: 8, yRadius: 8).addClip()
            image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private func blockRect(of run: NSRange, width: CGFloat) -> NSRect {
        let first = glyphIndexForCharacter(at: run.location)
        let last = glyphIndexForCharacter(at: NSMaxRange(run) - 1)
        let (top, bottom) = (lineFragmentRect(forGlyphAt: first, effectiveRange: nil), lineFragmentRect(forGlyphAt: last, effectiveRange: nil))
        return NSRect(x: 0, y: top.minY, width: width, height: bottom.maxY - top.minY)
    }

    override func drawGlyphs(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
        super.drawGlyphs(forGlyphRange: glyphs, at: origin)
        guard let storage = textStorage else { return }
        let characters = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        storage.enumerateAttribute(.widget, in: characters) { value, range, _ in
            guard let kind = (value as? Int).flatMap(Widget.init), revealedWidget?.location != range.location else { return }
            draw(kind, in: widgetRect(at: range.location).offsetBy(dx: origin.x, dy: origin.y))
        }
        storage.enumerateAttribute(.date, in: characters) { value, range, _ in
            guard let label = value as? FieldLabel, active.location == NSNotFound || !active.contains(range.location) else { return }
            draw(label, at: range.location, origin: origin)
        }
    }

    static var dateFont: NSFont { .systemFont(ofSize: 14, weight: .medium) }

    static func dateWidth(_ label: FieldLabel) -> CGFloat { label.text.size(withAttributes: [.font: dateFont]).width.rounded(.up) + 25 }

    private func draw(_ label: FieldLabel, at character: Int, origin: NSPoint) {
        let glyph = glyphIndexForCharacter(at: character)
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let place = location(forGlyphAt: glyph)
        let (x, baseline) = (origin.x + line.minX + place.x + 6, origin.y + line.minY + place.y)
        let color = label.quiet ? Theme.secondary : Theme.accent
        let look = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium).applying(.init(paletteColors: [color]))
        if let icon = NSImage(systemSymbolName: label.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(look) {
            icon.draw(in: NSRect(x: x, y: baseline - 5 - icon.size.height / 2, width: icon.size.width, height: icon.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        (label.text as NSString).draw(at: NSPoint(x: x + 19, y: baseline - Self.dateFont.ascender), withAttributes: [.font: Self.dateFont, .foregroundColor: color])
    }

    /// The circle itself, in the container's coordinates.
    func widgetRect(at character: Int) -> NSRect {
        let glyph = glyphIndexForCharacter(at: character)
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let place = location(forGlyphAt: glyph)
        let middle = line.minY + place.y - MarkdownStyle.size * 0.35
        return NSRect(x: line.minX + place.x, y: middle - 9, width: 18, height: 18)
    }

    private func draw(_ kind: Widget, in rect: NSRect) {
        switch kind {
        case .bullet:
            Theme.secondary.setFill()
            NSBezierPath(ovalIn: NSRect(x: rect.minX + 6, y: rect.midY - 2.5, width: 5, height: 5)).fill()
        case .open:
            Theme.ring.setStroke()
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 0.75, dy: 0.75))
            circle.lineWidth = 1.5
            circle.stroke()
        case .done:
            Theme.secondary.setFill()
            NSBezierPath(ovalIn: rect).fill()
            Theme.content.setStroke()
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: rect.minX + 4.8, y: rect.midY + 0.3))
            tick.line(to: NSPoint(x: rect.minX + 7.5, y: rect.midY + 3))
            tick.line(to: NSPoint(x: rect.maxX - 4.6, y: rect.midY - 3))
            (tick.lineWidth, tick.lineCapStyle, tick.lineJoinStyle) = (1.7, .round, .round)
            tick.stroke()
        }
    }
}

final class MarkdownTextView: CaretTextView {
    var onOpen: (LinkTarget) -> Void = { _ in }
    var onAttach: (_ name: String, _ data: Data) -> Void = { _, _ in }
    var onRecord: () -> Void = {}
    var completions: (String) -> [String] = { _ in [] }
    var onFocus: () -> Void = {}

    override func becomeFirstResponder() -> Bool {
        defer {
            DispatchQueue.main.async {
                self.onFocus()
                if let parent = self.superview { self.slash.prepare(in: parent) }
            }
        }
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        defer { DispatchQueue.main.async { self.onFocus() } }
        return super.resignFirstResponder()
    }

    /// The text itself. `string` copies the whole note each time, which is felt in long ones.
    private var characters: NSString { textStorage?.mutableString ?? "" }

    // MARK: Lists

    private var caretLine: NSRange { characters.lineRange(for: NSRange(location: selectedRange().location, length: 0)) }

    private func content(of line: NSRange) -> String { characters.substring(with: line).trimmingCharacters(in: .newlines) }

    private func isCode(_ line: NSRange) -> Bool {
        guard let storage = textStorage, line.location < storage.length else { return false }
        return storage.attribute(.block, at: line.location, effectiveRange: nil) as? Int == Block.code.rawValue
    }

    override func insertNewline(_ sender: Any?) {
        if let picked = slash.start.map({ _ in slash.items[slash.selected] }) { return insert(picked) }
        let (caret, line) = (selectedRange(), caretLine)
        let content = content(of: line)
        let column = caret.location - line.location
        let lead = String(content.prefix { $0 == " " || $0 == "\t" })
        guard caret.length == 0 else { return super.insertNewline(sender) }
        if isCode(line) { return insertText("\n" + (column >= lead.utf16.count ? lead : ""), replacementRange: caret) }
        if content.hasPrefix(">"), column > 0 {
            guard content.dropFirst().allSatisfy({ $0 == " " }) else { return insertText("\n> ", replacementRange: caret) }
            return insertText("", replacementRange: NSRange(location: line.location, length: content.utf16.count))
        }
        guard let item = ListItem(content), column >= item.length else { return super.insertNewline(sender) }
        if content.utf16.count == item.length {
            // Return on an empty item goes one level up, and in the end leaves the list.
            if !shiftListItem(right: false) { removeMarker(item, in: line) }
        } else {
            let next = item.next(lead: lead)
            if item.number == nil { insertText("\n" + next, replacementRange: caret) } else { renumberList(adding: next) }
        }
    }

    /// A new line in the same item.
    override func insertLineBreak(_ sender: Any?) {
        let item = ListItem(content(of: caretLine))
        insertText("\n" + String(repeating: " ", count: item.map { $0.indent + $0.bullet.utf16.count } ?? 0), replacementRange: selectedRange())
    }

    override func deleteBackward(_ sender: Any?) {
        let (caret, line) = (selectedRange(), caretLine)
        // The marker looks like one sign, so one key removes it.
        guard caret.length == 0, !isCode(line), let item = ListItem(content(of: line)), caret.location == line.location + item.length else {
            return super.deleteBackward(sender)
        }
        if !shiftListItem(right: false) { removeMarker(item, in: line) }
    }

    private func removeMarker(_ item: ListItem, in line: NSRange) {
        insertText("", replacementRange: NSRange(location: line.location, length: item.length))
        let end = NSMaxRange(caretLine)
        if item.number != nil, end < characters.length { renumberList(at: end) }
    }

    override func insertTab(_ sender: Any?) {
        if slash.start != nil { return insertNewline(sender) }
        if ListItem(content(of: caretLine)) == nil { super.insertTab(sender) } else { _ = shiftListItem(right: true) }
    }

    override func insertBacktab(_ sender: Any?) { _ = shiftListItem(right: false) }

    /// Moves the item under the text of the item above it, or back to the level of its parent.
    private func shiftListItem(right: Bool) -> Bool {
        let text = characters
        let line = caretLine
        guard let item = ListItem(content(of: line)), right || item.indent > 0 else { return false }
        var (indent, at) = (right ? item.indent : 0, line.location)
        while at > 0 {
            let above = text.lineRange(for: NSRange(location: at - 1, length: 0))
            let content = content(of: above)
            guard !content.isEmpty else { break }
            if let other = ListItem(content), right ? other.indent <= item.indent : other.indent < item.indent {
                if !right { indent = other.indent } else if other.indent == item.indent { indent = other.indent + other.bullet.utf16.count }
                break
            }
            at = above.location
        }
        guard indent != item.indent else { return right }
        replace(NSRange(location: line.location, length: item.indent), with: String(repeating: " ", count: indent))
        renumberList()
        return true
    }

    /// While a list gets new numbers: the lines that are new or whose text moved sideways. Everything else keeps its look.
    private(set) var renumbered: [NSRange]?

    /// Corrects the numbers of the list around the caret. `added` starts a new item at the caret, in the same change,
    /// because laying the list out once for the new line and again for the numbers takes twice as long.
    private func renumberList(at location: Int? = nil, adding added: String? = nil) {
        let text = characters
        let line = text.lineRange(for: NSRange(location: location ?? selectedRange().location, length: 0))
        /// Nil when the line is not part of the list; an item without a marker continues the one above it.
        func read(_ line: NSRange) -> (range: NSRange, item: ListItem?)? {
            var content = text.substring(with: line)
            // Reading a string of AppKit letter by letter is several times slower.
            content.makeContiguousUTF8()
            if let item = ListItem(content) { return (line, item) }
            return content.first == " " && content.contains { !$0.isWhitespace } ? (line, nil) : nil
        }
        guard let start = read(line) else { return }
        var above: [(range: NSRange, item: ListItem?)] = []
        var at = line.location
        while at > 0, let found = read(text.lineRange(for: NSRange(location: at - 1, length: 0))) {
            above.append(found)
            at = found.range.location
        }
        var lines = above.reversed() + [start]
        let new = added.flatMap { ListItem($0) }
        let split = lines.count
        if new != nil { lines.append((NSRange(location: NSMaxRange(line), length: 0), new)) }
        at = NSMaxRange(line)
        while at < text.length, let found = read(text.lineRange(for: NSRange(location: at, length: 0))) {
            lines.append(found)
            at = NSMaxRange(found.range)
        }
        var (places, texts, moved): ([NSRange], [String], [NSRange]) = ([], [], [])
        let caret = selectedRange()
        var (shift, caretShift) = (0, 0)
        for (i, value) in ListItem.renumber(lines.map(\.item)).enumerated() {
            if i == split, let added, let new, let number = value ?? new.number {
                let text = "\n" + added.prefix(new.indent) + new.numbered(number)
                places.append(caret)
                texts.append(text)
                shift += text.utf16.count
                caretShift += text.utf16.count
                // Both halves of the split line, up to its new end.
                moved.append(NSRange(location: caret.location + caretShift - text.utf16.count, length: NSMaxRange(line) - caret.location + text.utf16.count))
                continue
            }
            guard let value, let item = lines[i].item, let old = item.number else { continue }
            let (new, line) = (String(value), lines[i].range)
            // Leading zeros stay out of this: "01." is one digit longer than its number.
            let digits = item.bullet.utf16.count - 2
            let grown = new.utf16.count - digits
            places.append(NSRange(location: line.location + item.indent, length: digits))
            texts.append(new)
            if String(old).utf16.count != new.utf16.count { moved.append(NSRange(location: line.location + shift, length: line.length + grown)) }
            shift += grown
            if line.location < caret.location { caretShift += grown }
        }
        guard !places.isEmpty, let storage = textStorage else { return }
        keepCaretInUndo(at: caret.location)
        guard shouldChangeText(inRanges: places.map { NSValue(range: $0) }, replacementStrings: texts) else { return }
        renumbered = moved
        storage.beginEditing()
        for (place, text) in zip(places, texts).reversed() { storage.replaceCharacters(in: place, with: text) }
        storage.endEditing()
        renumbered = nil
        didChangeText()
        setSelectedRange(NSRange(location: caret.location + caretShift, length: 0))
        keepCaretInUndo(at: selectedRange().location)
        if added != nil { scrollRangeToVisible(selectedRange()) }
    }

    /// AppKit would select every changed number. Called on both sides of a change: undo ends with the first, redo with the second.
    private func keepCaretInUndo(at location: Int) {
        undoManager?.registerUndo(withTarget: self) {
            $0.setSelectedRange(NSRange(location: location, length: 0))
            $0.keepCaretInUndo(at: location)
        }
    }

    // MARK: Components after "/"

    let slash = SlashMenu()

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let typed = string as? String
        if typed == " ", let start = slash.start, let exact = slash.items.first(where: { $0.isCalled(slashText(from: start)) }) {
            return insert(exact)
        }
        super.insertText(string, replacementRange: replacementRange)
    }

    private var slashTyped = false

    /// Keys, dictation and Voice Control all pass through here.
    override func shouldChangeText(in range: NSRange, replacementString text: String?) -> Bool {
        slashTyped = text == "/"
        return super.shouldChangeText(in: range, replacementString: text)
    }

    func openSlash() {
        guard slashTyped, !hasMarkedText(), slash.start == nil else { return }
        slashTyped = false
        let (at, line) = (selectedRange().location - 1, caretLine)
        guard at >= 0, characters.character(at: at) == 47, !isCode(line) else { return }
        let before = at > line.location ? characters.substring(with: NSRange(location: at - 1, length: 1)) : " "
        guard before == " " || before == "\t" else { return }
        slash.onPick = { [weak self] in self?.insert($0) }
        slash.open(at: at)
    }

    private func slashText(from start: Int) -> String {
        let end = selectedRange().location
        guard end > start, end <= characters.length else { return "" }
        return characters.substring(with: NSRange(location: start + 1, length: end - start - 1))
    }

    /// Follows typing and the caret; called after every change of either.
    func refreshSlash() {
        guard let start = slash.start else { return }
        let (caret, text) = (selectedRange(), characters)
        guard caret.length == 0, caret.location > start, start < text.length, text.character(at: start) == 47,
              !slashText(from: start).contains("\n") else { return slash.close() }
        slash.filter(slashText(from: start))
        guard slash.start != nil, let layout, let parent = superview, let clip = enclosingScrollView else { return }
        let glyph = layout.glyphIndexForCharacter(at: start)
        let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let origin = textContainerOrigin
        let mark = NSRect(x: origin.x + line.minX + layout.location(forGlyphAt: glyph).x, y: origin.y + line.minY, width: 1, height: line.height)
        slash.place(beside: convert(mark, to: parent), in: parent, visible: clip.documentVisibleRect)
    }

    override func moveUp(_ sender: Any?) { slash.start == nil ? super.moveUp(sender) : slash.move(-1) }
    override func moveDown(_ sender: Any?) { slash.start == nil ? super.moveDown(sender) : slash.move(1) }
    override func cancelOperation(_ sender: Any?) { slash.start == nil ? super.cancelOperation(sender) : slash.close() }
    override func complete(_ sender: Any?) { slash.start == nil ? super.complete(sender) : slash.close() }

    func insert(_ component: Component) {
        guard let start = slash.start else { return }
        slash.close()
        let typed = NSRange(location: start, length: selectedRange().location - start)
        switch component.insert {
        case .line(let prefix):
            let line = caretLine
            let old = content(of: line)
            let item = ListItem(old)
            let heading = old.prefix { $0 == "#" }.count
            let known = item?.length ?? (old.hasPrefix("> ") ? 2 : (1...6).contains(heading) && old.dropFirst(heading).first == " " ? heading + 1 : 0)
            let length = min(known, start - line.location)
            let lead = item.map { String(old.prefix($0.indent)) } ?? ""
            let kept = characters.substring(with: NSRange(location: line.location + length, length: start - line.location - length))
            let keepsLead = ListItem(prefix) != nil
            let new = (keepsLead ? lead : "") + prefix + kept
            insertText(new, replacementRange: NSRange(location: line.location, length: NSMaxRange(typed) - line.location))
            if ListItem(prefix)?.number != nil { renumberList() }
        case .block(let block, let select):
            let line = caretLine
            let before = start == line.location ? "" : "\n"
            let rest = NSRange(location: NSMaxRange(typed), length: line.location + content(of: line).utf16.count - NSMaxRange(typed))
            insertText(before + block + (rest.length > 0 && !block.hasSuffix("\n") ? "\n" : ""), replacementRange: typed)
            setSelectedRange(NSRange(location: start + before.utf16.count + select.location, length: select.length))
        case .text(let text): insertText(text, replacementRange: typed)
        case .link:
            insertText("[[", replacementRange: typed)
        case .file:
            insertText("", replacementRange: typed)
            chooseFiles()
        case .recording:
            insertText("", replacementRange: typed)
            onRecord()
        }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        attach(panel.urls)
    }

    func toggleCheckbox(inLineAt location: Int) {
        let text = characters
        let line = text.lineRange(for: NSRange(location: min(location, text.length), length: 0))
        let content = text.substring(with: line)
        if let found = content.firstMatch(of: #/^[ \t]*[-*+] \[([ xX/-])\] /#) {
            let mark = NSRange(found.1.startIndex..<found.1.endIndex, in: content)
            replace(NSRange(location: line.location + mark.location, length: 1), with: found.1 == " " || found.1 == "/" ? "x" : " ")
        } else {
            let bullet = content.firstMatch(of: #/^[ \t]*[-*+] /#)
            let at = line.location + (bullet.map { ($0.0 as Substring).utf16.count } ?? content.prefix { $0 == " " || $0 == "\t" }.utf16.count)
            replace(NSRange(location: at, length: 0), with: bullet == nil ? "- [ ] " : "[ ] ")
        }
    }

    /// Adds the mark around the selection or the word at the caret, or takes it away.
    func wrapSelection(in mark: String) {
        let text = characters
        let (caret, size) = (selectedRange(), mark.utf16.count)
        var range = caret
        if caret.length == 0 {
            let letters = CharacterSet.alphanumerics
            func isWord(_ at: Int) -> Bool { UnicodeScalar(text.character(at: at)).map(letters.contains) ?? true }
            while range.location > 0, isWord(range.location - 1) { range = NSRange(location: range.location - 1, length: range.length + 1) }
            while NSMaxRange(range) < text.length, isWord(NSMaxRange(range)) { range.length += 1 }
        }
        let inside = text.substring(with: range)
        let outer = NSRange(location: range.location - size, length: range.length + 2 * size)
        // "*" also touches the inside of "**", which is another mark.
        func isMarked(_ range: NSRange) -> Bool {
            guard range.location >= 0, NSMaxRange(range) <= text.length else { return false }
            let found = text.substring(with: range)
            return found.hasPrefix(mark) && found.hasSuffix(mark)
        }
        let longer = NSRange(location: outer.location - 1, length: outer.length + 2)
        let isInBold = mark == "*" && isMarked(longer) && !isMarked(NSRange(location: outer.location - 2, length: outer.length + 4))
        if isMarked(outer), !isInBold {
            insertText(inside, replacementRange: outer)
            setSelectedRange(NSRange(location: caret.location - size, length: caret.length))
        } else {
            insertText(mark + inside + mark, replacementRange: range)
            setSelectedRange(NSRange(location: caret.location + size, length: caret.length))
        }
    }

    /// Keeps the caret where it was, unlike `insertText`.
    private func replace(_ range: NSRange, with text: String) {
        let caret = selectedRange()
        guard shouldChangeText(in: range, replacementString: text) else { return }
        textStorage?.replaceCharacters(in: range, with: text)
        didChangeText()
        let shift = range.location <= caret.location ? (text as NSString).length - range.length : 0
        setSelectedRange(NSRange(location: caret.location + shift, length: caret.length))
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1, let hit = character(at: event) {
            if let widget = (textStorage?.attribute(.widget, at: hit, effectiveRange: nil) as? Int).flatMap(Widget.init),
               widget != .bullet, layout?.revealedWidget?.contains(hit) != true {
                return toggleCheckbox(inLineAt: hit)
            }
            if let target = textStorage?.attribute(.target, at: hit, effectiveRange: nil) as? LinkTarget,
               event.modifierFlags.contains(.command) || !paragraphHasCaret(hit) {
                return onOpen(target)
            }
        }
        super.mouseDown(with: event)
    }

    var layout: MarkdownLayoutManager? { layoutManager as? MarkdownLayoutManager }

    private func paragraphHasCaret(_ character: Int) -> Bool {
        guard window?.firstResponder === self else { return false }
        let line = characters.lineRange(for: NSRange(location: character, length: 0))
        let caret = selectedRange().location
        return caret >= line.location && caret < NSMaxRange(line)
    }

    /// The character under the pointer, or nil when the pointer is beside the text.
    private func character(at event: NSEvent) -> Int? {
        guard let layout, let container = textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let origin = textContainerOrigin
        var point = convert(event.locationInWindow, from: nil)
        point.x -= origin.x
        point.y -= origin.y
        let glyph = layout.glyphIndex(for: point, in: container)
        let index = layout.characterIndexForGlyph(at: glyph)
        guard index < storage.length else { return nil }
        var widget = NSRange()
        if storage.attribute(.widget, at: index, effectiveRange: &widget) != nil {
            return layout.widgetRect(at: widget.location).insetBy(dx: -5, dy: -5).contains(point) ? widget.location : nil
        }
        if storage.attribute(.picture, at: index, effectiveRange: nil) != nil { return index }
        let bounds = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        return bounds.insetBy(dx: -2, dy: -2).contains(point) ? index : nil
    }

    // MARK: Pictures and files

    override func paste(_ sender: Any?) { if !attach(from: .general) { pasteAsPlainText(sender) } }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let point = convert(sender.draggingLocation, from: nil)
        if sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
            setSelectedRange(NSRange(location: characterIndexForInsertion(at: point), length: 0))
            return attach(from: sender.draggingPasteboard)
        }
        return super.performDragOperation(sender)
    }

    @discardableResult
    private func attach(_ files: [URL]) -> Bool {
        let readable = files.compactMap { file in (try? Data(contentsOf: file)).map { (file.lastPathComponent, $0) } }
        readable.forEach(onAttach)
        return !readable.isEmpty
    }

    private func attach(from board: NSPasteboard) -> Bool {
        let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !files.isEmpty { return attach(files) }
        guard board.string(forType: .string) == nil,
              let image = NSImage(pasteboard: board), let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return false }
        let stamp = Date.now.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)", timeZone: .current, calendar: .current))
        onAttach(tr("Image \(stamp).png"), png)
        return true
    }

    // MARK: Link suggestions

    /// Text typed after `[[`, up to the caret.
    private var openLink: NSRange? {
        let caret = selectedRange()
        guard caret.length == 0 else { return nil }
        let text = characters
        let line = text.lineRange(for: caret)
        let before = NSRange(location: line.location, length: caret.location - line.location)
        let open = text.range(of: "[[", options: .backwards, range: before)
        guard open.location != NSNotFound else { return nil }
        let typed = NSRange(location: NSMaxRange(open), length: caret.location - NSMaxRange(open))
        return text.substring(with: typed).contains("]") ? nil : typed
    }

    override var rangeForUserCompletion: NSRange { openLink ?? NSRange(location: NSNotFound, length: 0) }

    override func completions(forPartialWordRange range: NSRange, indexOfSelectedItem index: UnsafeMutablePointer<Int>) -> [String]? {
        guard range.location != NSNotFound else { return nil }
        index.pointee = -1
        return completions(characters.substring(with: range))
    }

    override func insertCompletion(_ word: String, forPartialWordRange range: NSRange, movement: Int, isFinal: Bool) {
        // Only an accepted name enters the note; browsing the list must not autosave.
        guard isFinal, movement == NSTextMovement.return.rawValue || movement == NSTextMovement.tab.rawValue || movement == NSTextMovement.other.rawValue else { return }
        let end = NSMaxRange(range)
        let text = characters
        let closed = end + 2 <= text.length && text.substring(with: NSRange(location: end, length: 2)) == "]]"
        insertText(word + (closed ? "" : "]]"), replacementRange: range)
    }

    func suggestLinks() { if openLink != nil { complete(nil) } }
}

import AppKit

final class MarkdownTextView: CaretTextView {
    let engine: MarkdownEngine
    var onOpen: (LinkTarget) -> Void = { _ in }
    var onAttach: (_ name: String, _ data: Data) -> Void = { _, _ in }
    var onFiles: ([URL]) -> Void = { _ in }
    /// Files that exist only until this returns.
    var onPromised: ([URL]) async -> Void = { _ in }
    var onRecord: () -> Void = {}
    var completions: (String) -> [String] = { _ in [] }
    var onFocus: () -> Void = {}

    init(engine: MarkdownEngine) {
        self.engine = engine
        super.init(frame: .zero, textContainer: engine.container)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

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

    override func draw(_ dirty: NSRect) {
        layout?.drawMarks(at: textContainerOrigin, margin: 10)
        drawFolds(in: dirty)
        super.draw(dirty)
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
        guard caret.length == 0 else { return super.insertNewline(sender) }
        if let table { return returnIn(table) }
        defer { writeDate(endingAt: caret.location) }
        switch MarkdownEdit.afterReturn(in: content(of: line), column: caret.location - line.location, isCode: isCode(line)) {
        case .plain: super.insertNewline(sender)
        case .insert(let text): insertText(text, replacementRange: caret)
        case .removeStart(let length): insertText("", replacementRange: NSRange(location: line.location, length: length))
        // Return on an empty item goes one level up, and in the end leaves the list.
        case .leaveItem(let item): if !shiftListItem(right: false) { removeMarker(item, in: line) }
        case .newItem(let next, let isNumbered): if isNumbered { renumberList(adding: next) } else { insertText("\n" + next, replacementRange: caret) }
        }
    }

    /// A new line in the same item.
    override func insertLineBreak(_ sender: Any?) {
        if table != nil { return insertNewline(sender) }
        let item = ListItem(content(of: caretLine))
        insertText("\n" + String(repeating: " ", count: item.map { $0.indent + $0.bullet.utf16.count } ?? 0), replacementRange: selectedRange())
    }

    override func deleteBackward(_ sender: Any?) {
        let (caret, line) = (selectedRange(), caretLine)
        if caret.length == 0, let table, table.startsCell(caret.location) {
            if table.isEmptyRow { change(table, .deleteRow) }
            return
        }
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
        if let table { return move(in: table, forward: true) }
        if ListItem(content(of: caretLine)) == nil { super.insertTab(sender) } else { _ = shiftListItem(right: true) }
    }

    override func insertBacktab(_ sender: Any?) { if let table { move(in: table, forward: false) } else { _ = shiftListItem(right: false) } }

    // MARK: Tables

    private var table: TableEdit? { textStorage.flatMap { TableEdit(in: $0, at: selectedRange().location) } }

    /// Past the last cell, Tab adds a row.
    private func move(in table: TableEdit, forward: Bool) {
        if let cell = table.neighbour(forward: forward) { setSelectedRange(cell) } else if forward { change(table, .rowBelow) }
    }

    /// Return adds a row. In an empty last row it leaves the table, as an empty item leaves its list.
    private func returnIn(_ table: TableEdit) {
        guard table.isEmptyRow, table.isLastRow else { return change(table, .rowBelow) }
        insertText("\n", replacementRange: table.rowRange)
    }

    func change(_ table: TableEdit, _ action: TableEdit.Action) {
        guard let new = table.applying(action) else { return }
        breakUndoCoalescing()
        insertText(new.text, replacementRange: table.range)
        setSelectedRange(NSRange(location: table.range.location + new.caret, length: 0))
        breakUndoCoalescing()
    }

    @objc private func changeTable(_ item: NSMenuItem) {
        if let table, let action = item.representedObject as? TableEdit.Action { change(table, action) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let menu = super.menu(for: event), let table else { return super.menu(for: event) }
        let actions = NSMenu()
        for action in TableEdit.Action.allCases {
            if [.columnBefore, .left].contains(action) { actions.addItem(.separator()) }
            let item = NSMenuItem(title: action.name, action: #selector(changeTable), keyEquivalent: "")
            (item.target, item.representedObject) = (self, action)
            item.image = NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil)
            item.isEnabled = table.applying(action) != nil
            actions.addItem(item)
        }
        actions.autoenablesItems = false
        let item = NSMenuItem(title: tr("Table"), action: nil, keyEquivalent: "")
        item.submenu = actions
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
        return menu
    }

    /// Moves the item under the text of the item above it, or back to the level of its parent.
    private func shiftListItem(right: Bool) -> Bool {
        let line = caretLine
        guard let item = ListItem(content(of: line)), right || item.indent > 0 else { return false }
        let indent = MarkdownEdit.indent(of: item, in: line, of: characters, shifted: right)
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
        let caret = selectedRange()
        guard let storage = textStorage, let change = MarkdownEdit.renumber(characters, at: location ?? caret.location, caret: caret, adding: added) else { return }
        keepCaretInUndo(at: caret.location)
        guard shouldChangeText(inRanges: change.places.map { NSValue(range: $0) }, replacementStrings: change.texts) else { return }
        renumbered = change.moved
        storage.beginEditing()
        for (place, text) in zip(change.places, change.texts).reversed() { storage.replaceCharacters(in: place, with: text) }
        storage.endEditing()
        renumbered = nil
        didChangeText()
        setSelectedRange(NSRange(location: caret.location + change.caretShift, length: 0))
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
        let end = selectedRange().location
        super.insertText(string, replacementRange: replacementRange)
        if let typed, replacementRange.location == NSNotFound, MarkdownEdit.endsWord(typed) { writeDate(endingAt: end) }
    }

    var writesDates = true
    /// The fonts of the engine, for the caret on an empty line.
    var look = MarkdownLook.standard

    /// Code has to stay as it was typed.
    override func handleTextCheckingResults(_ results: [NSTextCheckingResult], forRange range: NSRange, types: NSTextCheckingTypes, options: [NSSpellChecker.OptionKey: Any] = [:], orthography: NSOrthography, wordCount: Int) {
        let results = results.filter { result in
            let rewrites: NSTextCheckingResult.CheckingType = [.quote, .dash, .replacement, .correction]
            return !rewrites.contains(result.resultType) || !isCode(characters.lineRange(for: NSRange(location: result.range.location, length: 0)))
        }
        super.handleTextCheckingResults(results, forRange: range, types: types, options: options, orthography: orthography, wordCount: wordCount)
    }

    /// Turns `@tomorrow` into the date once the word has ended. Undo brings the word back and leaves what was typed after it.
    private func writeDate(endingAt end: Int) {
        guard writesDates, !hasMarkedText(), let date = MarkdownEdit.date(in: characters, endingAt: end), !isCode(characters.lineRange(for: date.range)) else { return }
        breakUndoCoalescing()
        undoManager?.startNewGroup()
        // Undo selects the word it brings back, and the next letter would replace it. What is registered first is undone last.
        let caret = selectedRange()
        undoManager?.registerUndo(withTarget: self) { view in MainActor.assumeIsolated { view.setSelectedRange(caret) } }
        replace(date.range, with: date.text)
        breakUndoCoalescing()
    }

    private var slashTyped = false

    /// Keys, dictation and Voice Control all pass through here.
    override func shouldChangeText(in range: NSRange, replacementString text: String?) -> Bool {
        if let text, !engine.allowsEdit(of: range, with: text) { return false }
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
        if let edit = component.edit(characters, typed: typed, line: caretLine) {
            insertText(edit.text, replacementRange: edit.range)
            setSelectedRange(edit.select)
            if case .line(let prefix) = component.insert, ListItem(prefix)?.number != nil { renumberList() }
            return
        }
        if case .link = component.insert { return insertText("[[", replacementRange: typed) }
        insertText("", replacementRange: typed)
        if case .file = component.insert { chooseFiles() } else { onRecord() }
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        onFiles(panel.urls)
    }

    func toggleCheckbox(inLineAt location: Int) {
        let change = MarkdownEdit.toggleCheckbox(in: characters, at: location)
        replace(change.range, with: change.text)
    }

    /// Adds the mark around the selection or the word at the caret, or takes it away.
    func wrapSelection(in mark: String) {
        let change = MarkdownEdit.wrap(selectedRange(), of: characters, in: mark)
        insertText(change.text, replacementRange: change.range)
        setSelectedRange(change.selection)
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

    // MARK: Folding

    /// The heading under the pointer, which shows its arrow.
    private var pointed: Int? { didSet { if pointed != oldValue { needsDisplay = true } } }

    private func drawFolds(in dirty: NSRect) {
        guard let layout, let container = textContainer, let storage = textStorage, storage.length > 0 else { return }
        let glyphs = layout.glyphRange(forBoundingRect: dirty.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y), in: container)
        let visible = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        // A folded heading keeps its arrow.
        var arrows = layout.folds.filter { $0.location > 0 && NSLocationInRange($0.location - 1, visible) }.map { characters.lineRange(for: NSRange(location: $0.location, length: 0)).location }
        if let pointed, pointed < storage.length, !arrows.contains(pointed), engine.section(at: pointed) != nil { arrows.append(pointed) }
        layout.drawFolds(in: visible, at: textContainerOrigin, arrows: arrows)
    }

    /// The heading of the section with the caret.
    var sectionStart: Int {
        let caret = selectedRange().location
        return engine.headings().last { $0.id <= caret }?.id ?? 0
    }

    /// Puts the caret after a heading and brings it to the top of the window.
    func show(_ heading: Heading) {
        guard let layout, let container = textContainer, let column = superview, let clip = enclosingScrollView?.contentView, heading.id < characters.length else { return }
        engine.reveal(heading.id)
        let line = characters.lineRange(for: NSRange(location: heading.id, length: 0))
        window?.makeFirstResponder(self)
        setSelectedRange(NSRange(location: NSMaxRange(line) - (characters.character(at: NSMaxRange(line) - 1) == 10 ? 1 : 0), length: 0))
        layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: NSMaxRange(line)))
        column.layoutSubtreeIfNeeded()
        let area = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: line, actualCharacterRange: nil), in: container)
        let top = convert(NSPoint(x: 0, y: area.minY + textContainerOrigin.y), to: column).y - 64
        let place = NSPoint(x: 0, y: min(max(top, 0), max(column.frame.height - clip.bounds.height, 0)))
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.28
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            clip.animator().setBoundsOrigin(place)
        }
        enclosingScrollView?.reflectScrolledClipView(clip)
    }

    /// The line under the pointer, when it is a heading.
    private func heading(at event: NSEvent) -> Int? {
        guard let layout, let container = textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        let place = NSPoint(x: max(point.x - textContainerOrigin.x, 0), y: point.y - textContainerOrigin.y)
        let glyph = layout.glyphIndex(for: place, in: container)
        let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let index = layout.characterIndexForGlyph(at: glyph)
        guard place.y >= line.minY, place.y <= line.maxY, index < storage.length, storage.attribute(.heading, at: index, effectiveRange: nil) != nil else { return nil }
        return characters.lineRange(for: NSRange(location: index, length: 0)).location
    }

    /// The heading whose arrow or dots are under the pointer.
    private func foldSign(at event: NSEvent) -> Int? {
        guard let layout, let heading = heading(at: event) else { return nil }
        let fold = engine.fold(behind: heading)
        guard fold != nil || engine.section(at: heading) != nil else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        let place = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        return ([layout.arrowRect(at: heading)] + (fold.map { [layout.dotsRect(of: $0)] } ?? [])).contains { $0.insetBy(dx: -2, dy: -3).contains(place) } ? heading : nil
    }

    private var pointer: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard pointer == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        pointer = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        pointed = heading(at: event)
        if pointed != nil, foldSign(at: event) != nil { NSCursor.pointingHand.set() }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        pointed = nil
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        if let heading = foldSign(at: event) { return engine.toggleFold(at: heading) }
        if event.clickCount == 1, !event.modifierFlags.contains(.shift), openRow(at: event) { return }
        if event.clickCount == 1, let hit = character(at: event) {
            if let widget = (textStorage?.attribute(.widget, at: hit, effectiveRange: nil) as? Int).flatMap(Widget.init),
               widget != .bullet, layout?.revealedWidget?.contains(hit) != true {
                return toggleCheckbox(inLineAt: hit)
            }
            if let target = engine.target(at: hit),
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

    /// A row that wraps shows its Markdown only with the caret, so a click there goes to the cell that was clicked.
    private func openRow(at event: NSEvent) -> Bool {
        guard let layout, let container = textContainer, let storage = textStorage, storage.length > 0 else { return false }
        let point = convert(event.locationInWindow, from: nil)
        let place = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let index = layout.characterIndexForGlyph(at: layout.glyphIndex(for: place, in: container))
        guard index < storage.length, let row = storage.attribute(.table, at: index, effectiveRange: nil) as? TableRow, row.kind != .separator, layout.isDrawn(row, at: index) else { return false }
        let line = characters.lineRange(for: NSRange(location: index, length: 0))
        guard layout.rowRect(of: line, row: row).contains(place) else { return false }
        let column = row.parts.cells.indices.last { row.grid.start(of: $0) <= place.x } ?? 0
        window?.makeFirstResponder(self)
        setSelectedRange(NSRange(location: line.location + NSMaxRange(row.parts.cells[column]), length: 0))
        return true
    }

    // MARK: Pictures and files

    override func paste(_ sender: Any?) { if !attach(from: .general) { pasteAsPlainText(sender) } }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let point = convert(sender.draggingLocation, from: nil)
        let board = sender.draggingPasteboard
        if board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
            setSelectedRange(NSRange(location: characterIndexForInsertion(at: point), length: 0))
            return attach(from: board)
        }
        if let promises = board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver], !promises.isEmpty {
            setSelectedRange(NSRange(location: characterIndexForInsertion(at: point), length: 0))
            receive(promises)
            return true
        }
        return super.performDragOperation(sender)
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) } + [.png, .tiff]
    }

    /// Photos and Mail drag a promise and write the file only when it is dropped.
    private func receive(_ promises: [NSFilePromiseReceiver]) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "noter-drop-\(UUID().uuidString)")
        let queue = OperationQueue()
        Task {
            defer { try? FileManager.default.removeItem(at: folder) }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var files: [URL] = []
            for promise in promises {
                let file = await withCheckedContinuation { done in
                    promise.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: queue) { @Sendable url, error in done.resume(returning: error == nil ? url : nil) }
                }
                file.map { files.append($0) }
            }
            await onPromised(files)
        }
    }

    private func attach(from board: NSPasteboard) -> Bool {
        let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !files.isEmpty {
            onFiles(files)
            return true
        }
        guard board.string(forType: .string) == nil,
              let image = NSImage(pasteboard: board), let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return false }
        onAttach(NotesModel.pictureName("png"), png)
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

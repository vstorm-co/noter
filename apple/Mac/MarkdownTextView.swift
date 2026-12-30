import AppKit

final class MarkdownTextView: CaretTextView {
    var onOpen: (LinkTarget) -> Void = { _ in }
    var onAttach: (_ name: String, _ data: Data) -> Void = { _, _ in }
    var onFiles: ([URL]) -> Void = { _ in }
    /// Files that exist only until this returns.
    var onPromised: ([URL]) async -> Void = { _ in }
    var onRecord: () -> Void = {}
    var completions: (String) -> [String] = { _ in [] }
    var target: (Int) -> LinkTarget? = { _ in nil }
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

    override func draw(_ dirty: NSRect) {
        layout?.drawMarks(at: textContainerOrigin, margin: 10)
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

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1, let hit = character(at: event) {
            if let widget = (textStorage?.attribute(.widget, at: hit, effectiveRange: nil) as? Int).flatMap(Widget.init),
               widget != .bullet, layout?.revealedWidget?.contains(hit) != true {
                return toggleCheckbox(inLineAt: hit)
            }
            if let target = target(hit),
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

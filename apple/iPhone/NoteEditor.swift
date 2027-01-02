import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Commands from the menu of the note to the editor on screen.
final class EditorProxy {
    weak var textView: NoteTextView?
    func focus() { textView?.becomeFirstResponder() }
    func insert(_ text: String) {
        guard let textView else { return }
        textView.edit(textView.selectedRange, with: text)
    }

    /// Puts lines of their own at the caret. Returns whether there was an editor to take them.
    func insert(lines: String) -> Bool {
        guard let textView else { return false }
        textView.insert(lines: lines)
        return true
    }

    func headings() -> [Heading] { textView?.headings ?? [] }
    func show(_ heading: Heading) { textView?.show(heading) }

    /// Marks what is being heard; nil when nothing is.
    func follow(_ recording: String?, at time: TimeInterval = 0) { textView?.follow(recording, at: time) }
}

struct NoteEditor<Header: View, Footer: View>: UIViewRepresentable {
    let document: Document
    let proxy: EditorProxy
    let onChange: (String) -> Void
    let onOpen: (LinkTarget) -> Void
    let onLink: () -> Void
    /// Nil asks where the picture should come from.
    let onPicture: (PictureSource?) -> Void
    let onRecord: () -> Void
    let onAttach: ([NewPicture]) -> Void
    let picture: (LinkTarget, @escaping @MainActor () -> Void) -> UIImage?
    @ViewBuilder let header: () -> Header
    @ViewBuilder let footer: () -> Footer
    @AppStorage(Preference.textSize) private var textSize = PhoneText.standard
    @AppStorage(Preference.dateWords) private var dateWords = true
    let textStyle = TextStyleSetting()
    // Read here so that a change of the system's text size arrives as an update.
    @Environment(\.dynamicTypeSize) private var typeSize

    func makeCoordinator() -> NoteEditorCoordinator { NoteEditorCoordinator() }

    func makeUIView(context: Context) -> NoteTextView {
        proxy.textView = context.coordinator.textView
        update(context.coordinator)
        return context.coordinator.textView
    }

    func updateUIView(_ view: NoteTextView, context: Context) { update(context.coordinator) }

    private func update(_ coordinator: NoteEditorCoordinator) {
        coordinator.onChange = onChange
        coordinator.engine.picture = picture
        (coordinator.textView.onOpen, coordinator.textView.onLink) = (onOpen, onLink)
        (coordinator.textView.onPicture, coordinator.textView.onAttach, coordinator.textView.onRecord) = (onPicture, onAttach, onRecord)
        coordinator.set(scale: PhoneText.scale(textSize, typeSize), style: textStyle.style)
        coordinator.textView.writesDates = dateWords
        // Both follow the document on their own; building them again would cost time on every key.
        if !coordinator.isShowing(document) { coordinator.textView.set(header: AnyView(header()), footer: AnyView(footer())) }
        coordinator.show(document.body, of: document)
    }
}

/// The size of text in notes: the choice in the settings of Noter, grown by the text size of the system.
enum PhoneText {
    static let standard = 17.0
    static let sizes = [15.0, 17.0, 19.0, 21.0]

    static func scale(_ size: Double, _ typeSize: DynamicTypeSize) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        return UIFontMetrics(forTextStyle: .body).scaledValue(for: size, compatibleWith: traits) / MarkdownStyle.size
    }
}

final class NoteEditorCoordinator: NSObject, UITextViewDelegate {
    let engine = MarkdownEngine(width: 320)
    let textView: NoteTextView
    private var shown: ObjectIdentifier?
    /// What the editor last reported, so its own change is recognised without comparing the whole note.
    private var reported = ""
    var onChange: (String) -> Void = { _ in }

    override init() {
        textView = NoteTextView(engine: engine)
        super.init()
        textView.delegate = self
        engine.onRestyle = { [weak self] in self?.textView.setNeedsLayout() }
        engine.onMark = { [weak self] in self?.textView.setNeedsDisplay() }
    }

    func isShowing(_ document: Document) -> Bool { shown == ObjectIdentifier(document) }

    func set(scale: CGFloat, style: TextStyle = TextStyle()) {
        guard engine.look.scale != scale || engine.look.style != style else { return }
        engine.set(look: MarkdownLook(scale: scale, style: style))
        (textView.font, textView.typingAttributes) = (nil, engine.look.base)
        textView.setNeedsLayout()
    }

    /// Loads a note, or replaces its text after an outside change while keeping the caret.
    func show(_ text: String, of document: Document) {
        let isNew = shown != ObjectIdentifier(document)
        guard isNew || (text != reported && text != textView.text) else { return }
        let old = reported
        (shown, reported) = (ObjectIdentifier(document), text)
        let (caret, folded) = (textView.selectedRange, isNew ? [] : engine.foldedLines)
        engine.replacing = true
        engine.forgetCaret()
        engine.prepare(for: text)
        engine.storage.replaceCharacters(in: NSRange(location: 0, length: engine.storage.length), with: text)
        engine.fold(lines: folded)
        textView.selectedRange = NSRange(location: isNew ? 0 : min(caret.location, engine.storage.length), length: 0)
        textView.undoManager?.removeAllActions()
        engine.replacing = false
        if !isNew { engine.showFresh(since: old) }
        textView.setNeedsLayout()
        updateActive()
    }

    private func updateActive() {
        if engine.updateActive(caret: textView.selectedRange, focused: textView.isFirstResponder) { textView.setNeedsDisplay() }
    }

    // MARK: UITextViewDelegate

    func textViewDidBeginEditing(_ view: UITextView) { updateActive() }
    func textViewDidEndEditing(_ view: UITextView) {
        textView.slash.close()
        updateActive()
    }

    /// Where the caret was before it moved.
    private var caret = NSRange()

    func textView(_ view: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let table = TableEdit(in: engine.storage, at: range.location) else { return nil }
        let actions = TableEdit.Action.allCases.map { action in
            UIAction(title: action.name, image: UIImage(systemName: action.symbol), attributes: table.applying(action) == nil ? .disabled : []) { [weak self] _ in self?.textView.change(table, action) }
        }
        return UIMenu(children: [UIMenu(title: tr("Table"), children: actions)] + suggestedActions)
    }

    func textViewDidChangeSelection(_ view: UITextView) {
        guard !engine.replacing else { return }
        let place = engine.pastSeparator(from: caret, to: engine.outsideFolds(from: caret, to: view.selectedRange, byKey: false))
        caret = place
        // Setting it calls this again.
        if place != view.selectedRange { return view.selectedRange = place }
        // Otherwise the line after a heading would start with the letters of a heading.
        view.typingAttributes = engine.look.base
        updateActive()
        textView.refreshSlash()
        textView.bar.update()
    }

    func textViewDidChange(_ view: UITextView) {
        guard !engine.replacing else { return }
        reported = view.text
        view.typingAttributes = engine.look.base
        onChange(reported)
        textView.writeDate()
        textView.openSlash()
        textView.refreshSlash()
        textView.bar.update()
        textView.setNeedsLayout()
    }

    func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        textView.slashTyped = text == "/"
        guard engine.allowsEdit(of: range, with: text) else { return false }
        guard view.markedTextRange == nil else { return true }
        if textView.pickFromSlash(with: text) { return false }
        textView.wordEnd = text == "\n" || MarkdownEdit.endsWord(text) ? range.location : nil
        if text == "\n" { return textView.insertReturn(at: range) }
        return text.isEmpty ? textView.deleteBackward(range) : true
    }
}

/// The text of a note with its title above and the notes that link to it below, scrolling together.
final class NoteTextView: UITextView, UIGestureRecognizerDelegate {
    private static let side: CGFloat = 20
    private let engine: MarkdownEngine
    private let header = HostedView()
    private let footer = HostedView()
    private(set) lazy var bar = EditorBar(textView: self)
    var onOpen: (LinkTarget) -> Void = { _ in }
    var onLink: () -> Void = {}
    var onPicture: (PictureSource?) -> Void = { _ in }
    var onRecord: () -> Void = {}
    var onAttach: ([NewPicture]) -> Void = { _ in }

    init(engine: MarkdownEngine) {
        self.engine = engine
        super.init(frame: .zero, textContainer: engine.container)
        backgroundColor = .clear
        tintColor = Theme.accent
        alwaysBounceVertical = true
        keyboardDismissMode = .interactive
        contentInsetAdjustmentBehavior = .always
        // These would rewrite Markdown markers while typing.
        (smartQuotesType, smartDashesType, smartInsertDeleteType) = (.no, .no, .no)
        typingAttributes = engine.look.base
        accessibilityLabel = tr("Note text")
        isFindInteractionEnabled = true
        inputAccessoryView = bar
        for host in [header, footer] {
            host.onResize = { [weak self] in self?.setNeedsLayout() }
            addSubview(host)
        }
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.delegate = self
        addGestureRecognizer(tap)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    private var characters: NSString { engine.storage.mutableString }

    // MARK: Layout

    func set(header: AnyView, footer: AnyView) {
        self.header.set(header)
        self.footer.set(footer)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        let width = min(bounds.width - safeAreaInsets.left - safeAreaInsets.right - 2 * Self.side, 640)
        guard width > 0 else { return super.layoutSubviews() }
        let left = ((bounds.width - width) / 2 - safeAreaInsets.left).rounded()
        let (top, bottom) = (header.height(width: width), footer.height(width: width))
        let insets = UIEdgeInsets(top: 8 + top + 12, left: left, bottom: 28 + bottom + 40, right: left)
        if textContainerInset != insets { textContainerInset = insets }
        super.layoutSubviews()
        engine.fitPictures(in: width)
        engine.fitTables()
        header.frame = CGRect(x: left, y: 8, width: width, height: top)
        engine.layout.ensureLayout(for: engine.container)
        let end = insets.top + engine.layout.usedRect(for: engine.container).height
        footer.frame = CGRect(x: left, y: end + 28, width: width, height: bottom)
    }

    /// The caret stands on the baseline and has the height of the letters. The line itself is taller, with more room above a heading.
    override func caretRect(for position: UITextPosition) -> CGRect {
        var rect = super.caretRect(for: position)
        let (storage, layout, at) = (engine.storage, engine.layout, offset(from: beginningOfDocument, to: position))
        guard rect.height.isFinite else { return rect }
        let isAfterLastLine = at >= storage.length && (at == 0 || characters.character(at: at - 1) == 10)
        guard !isAfterLastLine else {
            let (font, line) = (engine.look.body, layout.extraLineFragmentRect)
            let baseline = layout.middleBaseline(of: font, height: line.height)
            return CGRect(x: rect.minX, y: textContainerInset.top + line.minY + baseline - font.ascender, width: rect.width, height: font.ascender - font.descender)
        }
        let index = min(at, storage.length - 1)
        guard let font = storage.attribute(.font, at: index, effectiveRange: nil) as? UIFont else { return rect }
        let glyph = layout.glyphIndexForCharacter(at: index)
        let baseline = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + layout.location(forGlyphAt: glyph).y
        (rect.origin.y, rect.size.height) = (textContainerInset.top + baseline - font.ascender, font.ascender - font.descender)
        return rect
    }

    // MARK: Recordings

    /// The text moves along only when the last thing said was on screen: the reader may be looking at something else.
    func follow(_ recording: String?, at time: TimeInterval) {
        let last = engine.layout.spoken.flatMap(area)
        guard let paragraph = engine.follow(recording, at: time), let next = area(of: paragraph) else { return }
        let seen = bounds.inset(by: adjustedContentInset)
        guard let last, seen.intersects(last), !seen.insetBy(dx: 0, dy: 120).intersects(next) else { return }
        let highest = contentSize.height + adjustedContentInset.bottom - bounds.height
        let top = min(max(next.minY - bounds.height / 3, -adjustedContentInset.top), max(highest, -adjustedContentInset.top))
        setContentOffset(CGPoint(x: contentOffset.x, y: top), animated: !UIAccessibility.isReduceMotionEnabled)
    }

    var headings: [Heading] { engine.headings() }

    func show(_ heading: Heading) {
        engine.reveal(heading.id)
        layoutIfNeeded()
        guard heading.id < characters.length, let area = area(of: characters.lineRange(for: NSRange(location: heading.id, length: 0))) else { return }
        let highest = max(contentSize.height + adjustedContentInset.bottom - bounds.height, -adjustedContentInset.top)
        setContentOffset(CGPoint(x: contentOffset.x, y: min(max(area.minY - adjustedContentInset.top - 12, -adjustedContentInset.top), highest)), animated: !UIAccessibility.isReduceMotionEnabled)
    }

    private func area(of characters: NSRange) -> CGRect? {
        guard NSMaxRange(characters) <= engine.storage.length else { return nil }
        let glyphs = engine.layout.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
        return engine.layout.boundingRect(forGlyphRange: glyphs, in: engine.container).offsetBy(dx: textContainerInset.left, dy: textContainerInset.top)
    }

    // MARK: Tapping

    /// What a tap at this point does instead of placing the caret: a checkbox changes, a link opens.
    enum Hit: Equatable { case checkbox(Int), link(LinkTarget), fold(Int) }

    func hit(at point: CGPoint) -> Hit? {
        let storage = engine.storage
        guard storage.length > 0 else { return nil }
        let place = CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top)
        let glyph = engine.layout.glyphIndex(for: place, in: engine.container)
        let line = engine.layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        guard line.insetBy(dx: 0, dy: -4).contains(CGPoint(x: line.midX, y: place.y)) else { return nil }
        let index = engine.layout.characterIndexForGlyph(at: glyph)
        guard index < storage.length else { return nil }
        if let heading = heading(at: place, index) { return .fold(heading) }
        // The finger is wider than the sign, so the room beside it counts too.
        var widget = NSRange()
        let paragraph = characters.lineRange(for: NSRange(location: index, length: 0))
        for at in [index, paragraph.location + characters.substring(with: paragraph).prefix { $0 == " " || $0 == "\t" }.utf16.count] where at < storage.length {
            guard let kind = (storage.attribute(.widget, at: at, effectiveRange: &widget) as? Int).flatMap(Widget.init), kind != .bullet,
                  engine.layout.revealedWidget?.contains(at) != true else { continue }
            let rect = engine.layout.widgetRect(at: widget.location)
            let room = max(44 - rect.width, 0) / 2
            if CGRect(x: rect.minX - room, y: rect.midY - 22, width: rect.width + 2 * room, height: 44).contains(place) { return .checkbox(widget.location) }
        }
        guard !paragraphHasCaret(index), let target = engine.target(at: index) else { return nil }
        if storage.attribute(.picture, at: index, effectiveRange: nil) != nil { return .link(target) }
        let bounds = engine.layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: engine.container)
        return bounds.insetBy(dx: -6, dy: -6).contains(place) ? .link(target) : nil
    }

    /// The heading whose arrow or dots are under the finger.
    private func heading(at place: CGPoint, _ index: Int) -> Int? {
        guard engine.storage.attribute(.heading, at: index, effectiveRange: nil) != nil else { return nil }
        let heading = characters.lineRange(for: NSRange(location: index, length: 0)).location
        let fold = engine.fold(behind: heading)
        guard fold != nil || engine.section(at: heading) != nil else { return nil }
        let signs = [engine.layout.arrowRect(at: heading)] + (fold.map { [engine.layout.dotsRect(of: $0)] } ?? [])
        return signs.contains { $0.insetBy(dx: min(($0.width - 44) / 2, 0), dy: min(($0.height - 44) / 2, 0)).contains(place) } ? heading : nil
    }

    private func paragraphHasCaret(_ character: Int) -> Bool {
        isFirstResponder && NSLocationInRange(selectedRange.location, characters.lineRange(for: NSRange(location: character, length: 0)))
    }

    private var tapHit: Hit?

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard touch.view === self || touch.view?.isDescendant(of: header) != true && touch.view?.isDescendant(of: footer) != true else { return false }
        tapHit = hit(at: touch.location(in: self))
        return tapHit != nil
    }

    /// The gestures of the system would put the caret there and open the keyboard.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        !(other is UIPanGestureRecognizer) && other.view?.isDescendant(of: self) == true
    }

    @objc private func tapped() {
        switch tapHit {
        case .checkbox(let at):
            toggleCheckbox(at: at)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .link(let target): onOpen(target)
        case .fold(let heading): engine.toggleFold(at: heading)
        case nil: break
        }
    }

    // MARK: Editing

    /// Replaces text so that it can be undone. The system does not promise to tell the delegate about it, and twice does no harm.
    func edit(_ range: NSRange, with text: String, caret: NSRange? = nil) {
        guard let start = position(from: beginningOfDocument, offset: range.location), let end = position(from: start, offset: range.length),
              let place = textRange(from: start, to: end) else { return }
        replace(place, withText: text)
        if let caret { selectedRange = caret }
        delegate?.textViewDidChange?(self)
    }

    /// Where a word ended with the key that is being typed.
    fileprivate var wordEnd: Int?
    var writesDates = true

    /// Turns `@tomorrow` into the date once the word has ended. Undo brings the word back and leaves what was typed after it.
    fileprivate func writeDate() {
        guard let end = wordEnd else { return }
        wordEnd = nil
        guard writesDates, let date = MarkdownEdit.date(in: characters, endingAt: end), !isCode(characters.lineRange(for: date.range)) else { return }
        undoManager?.startNewGroup()
        edit(date.range, with: date.text, caret: NSRange(location: selectedRange.location + date.text.utf16.count - date.range.length, length: 0))
    }

    // MARK: Components after "/"

    let slash = SlashMenu()
    fileprivate(set) var slashTyped = false

    fileprivate func openSlash() {
        guard slashTyped, markedTextRange == nil, slash.start == nil else { return }
        slashTyped = false
        let (at, line) = (selectedRange.location - 1, caretLine)
        guard at >= 0, characters.character(at: at) == 47, !isCode(line) else { return }
        let before = at > line.location ? characters.substring(with: NSRange(location: at - 1, length: 1)) : " "
        guard before == " " || before == "\t" else { return }
        slash.onPick = { [weak self] in self?.pick($0) }
        slash.open(at: at)
    }

    /// Follows typing and the caret; called after every change of either.
    fileprivate func refreshSlash() {
        guard let start = slash.start else { return }
        guard let typed = slashText, !typed.contains("\n") else { return slash.close() }
        slash.filter(typed)
        guard slash.start != nil, let line = area(of: NSRange(location: start, length: 1)) else { return }
        slash.place(beside: line, in: self, visible: bounds.inset(by: adjustedContentInset))
    }

    /// What follows the `/`, up to the caret.
    private var slashText: String? {
        guard let start = slash.start, selectedRange.length == 0, selectedRange.location > start, selectedRange.location <= characters.length, characters.character(at: start) == 47 else { return nil }
        return characters.substring(with: NSRange(location: start + 1, length: selectedRange.location - start - 1))
    }

    /// Space takes the command that was typed in full, Return the first one in the list.
    fileprivate func pickFromSlash(with key: String) -> Bool {
        guard let typed = slashText, let item = key == "\n" ? slash.items.first : key == " " ? slash.items.first(where: { $0.isCalled(typed) }) : nil else { return false }
        pick(item)
        return true
    }

    private func pick(_ component: Component) {
        guard let start = slash.start else { return }
        slash.close()
        insert(component, over: NSRange(location: start, length: selectedRange.location - start))
    }

    /// From the button above the keyboard, where nothing was typed for it.
    func insert(_ component: Component) {
        // A change of the whole line may be asked for from the middle of its sign.
        if case .line = component.insert { return insert(component, over: NSRange(location: caretLine.location + content(of: caretLine).utf16.count, length: 0)) }
        insert(component, over: NSRange(location: selectedRange.location, length: 0))
    }

    private func insert(_ component: Component, over typed: NSRange) {
        if let change = component.edit(characters, typed: typed, line: characters.lineRange(for: NSRange(location: typed.location, length: 0))) {
            edit(change.range, with: change.text, caret: change.select)
            if case .line(let prefix) = component.insert, ListItem(prefix)?.number != nil { renumber(at: selectedRange.location) }
            return
        }
        if typed.length > 0 { edit(typed, with: "") }
        switch component.insert {
        case .link: onLink()
        case .file: onPicture(nil)
        case .recording: onRecord()
        case .line, .block, .text: break
        }
    }

    func insert(lines: String) {
        let before = selectedRange.location - caretLine.location
        edit(selectedRange, with: (before > 0 ? "\n" : "") + lines + "\n")
    }

    // MARK: Pasting

    /// Text wins: a cell of a spreadsheet, for one, comes with a picture of itself.
    private var pastesPicture: Bool { UIPasteboard.general.hasImages && !UIPasteboard.general.hasStrings }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        action == #selector(paste(_:)) && pastesPicture || super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        guard pastesPicture else { return super.paste(sender) }
        let board = UIPasteboard.general
        // The original file is smaller than one made again from its picture.
        for type in [UTType.jpeg, .png, .gif, .heic, .webP] {
            if let data = board.data(forPasteboardType: type.identifier) { return onAttach([NewPicture(name: NotesModel.pictureName(type.preferredFilenameExtension ?? "png"), data: data)]) }
        }
        if let data = board.image?.pngData() { onAttach([NewPicture(name: NotesModel.pictureName("png"), data: data)]) }
    }

    func toggleCheckbox(at location: Int) {
        let change = MarkdownEdit.toggleCheckbox(in: characters, at: location)
        let (caret, shift) = (selectedRange, change.text.utf16.count - change.range.length)
        edit(change.range, with: change.text, caret: NSRange(location: caret.location + (change.range.location <= caret.location ? shift : 0), length: caret.length))
    }

    func wrap(in mark: String) {
        let change = MarkdownEdit.wrap(selectedRange, of: characters, in: mark)
        edit(change.range, with: change.text, caret: change.selection)
    }

    /// Makes the line at the caret an item of a list, or plain text again.
    func toggleList() {
        let line = caretLine
        let content = content(of: line)
        if let item = ListItem(content) { return removeMarker(item, in: line) }
        let lead = content.prefix { $0 == " " || $0 == "\t" }.utf16.count
        edit(NSRange(location: line.location + lead, length: 0), with: "- ", caret: NSRange(location: selectedRange.location + 2, length: selectedRange.length))
    }

    private var caretLine: NSRange { characters.lineRange(for: NSRange(location: selectedRange.location, length: 0)) }
    private func content(of line: NSRange) -> String { characters.substring(with: line).trimmingCharacters(in: .newlines) }
    private func isCode(_ line: NSRange) -> Bool {
        line.location < engine.storage.length && engine.storage.attribute(.block, at: line.location, effectiveRange: nil) as? Int == Block.code.rawValue
    }

    /// Continues a list, a quote or the indent of code. Returns whether the system should put in the new line itself.
    func insertReturn(at caret: NSRange) -> Bool {
        let line = characters.lineRange(for: NSRange(location: caret.location, length: 0))
        guard caret.length == 0 else { return true }
        if let table = TableEdit(in: engine.storage, at: caret.location) {
            // In an empty last row Return leaves the table, as an empty item leaves its list.
            if table.isEmptyRow, table.isLastRow { edit(table.rowRange, with: "\n") } else { change(table, .rowBelow) }
            return false
        }
        switch MarkdownEdit.afterReturn(in: content(of: line), column: caret.location - line.location, isCode: isCode(line)) {
        case .plain: return true
        case .insert(let text): edit(caret, with: text)
        case .removeStart(let length): edit(NSRange(location: line.location, length: length), with: "")
        case .leaveItem(let item): leave(item, in: line)
        case .newItem(let next, let isNumbered): if isNumbered { renumber(at: caret.location, adding: next) } else { edit(caret, with: "\n" + next) }
        }
        return false
    }

    /// The marker looks like one sign, so one key removes it. Returns whether the system should delete itself.
    func deleteBackward(_ range: NSRange) -> Bool {
        let (caret, line) = (selectedRange, caretLine)
        if caret.length == 0, range.length == 1, let table = TableEdit(in: engine.storage, at: caret.location), table.startsCell(caret.location) {
            if table.isEmptyRow { change(table, .deleteRow) }
            return false
        }
        guard caret.length == 0, range.length == 1, NSMaxRange(range) == caret.location, !isCode(line),
              let item = ListItem(content(of: line)), caret.location == line.location + item.length else { return true }
        leave(item, in: line)
        return false
    }

    func change(_ table: TableEdit, _ action: TableEdit.Action) {
        guard let new = table.applying(action) else { return }
        undoManager?.startNewGroup()
        edit(table.range, with: new.text, caret: NSRange(location: table.range.location + new.caret, length: 0))
    }

    private func leave(_ item: ListItem, in line: NSRange) {
        guard item.indent > 0 else { return removeMarker(item, in: line) }
        let indent = MarkdownEdit.indent(of: item, in: line, of: characters, shifted: false)
        guard indent != item.indent else { return removeMarker(item, in: line) }
        let caret = selectedRange.location - item.indent + indent
        edit(NSRange(location: line.location, length: item.indent), with: String(repeating: " ", count: indent), caret: NSRange(location: caret, length: 0))
        renumber(at: caret)
    }

    private func removeMarker(_ item: ListItem, in line: NSRange) {
        let caret = max(selectedRange.location - item.length, line.location)
        edit(NSRange(location: line.location, length: item.length), with: "", caret: NSRange(location: caret, length: 0))
        let end = NSMaxRange(caretLine)
        if item.number != nil, end < characters.length { renumber(at: end) }
    }

    /// One change from the first new number to the last, so that one undo takes all of it back.
    private func renumber(at location: Int, adding added: String? = nil) {
        let caret = selectedRange
        guard let change = MarkdownEdit.renumber(characters, at: location, caret: caret, adding: added),
              let first = change.places.first else { return }
        let whole = change.places.dropFirst().reduce(first, NSUnionRange)
        let text = NSMutableString(string: characters.substring(with: whole))
        for (place, new) in zip(change.places, change.texts).reversed() {
            text.replaceCharacters(in: NSRange(location: place.location - whole.location, length: place.length), with: new)
        }
        edit(whole, with: text as String, caret: NSRange(location: caret.location + change.caretShift, length: 0))
    }
}

/// SwiftUI content inside the scrolling text; reports when its height changes.
private final class HostedView: UIView {
    private let host = UIHostingController(rootView: AnyView(EmptyView()))
    var onResize: () -> Void = {}

    init() {
        super.init(frame: .zero)
        host.view.backgroundColor = .clear
        host.safeAreaRegions = []
        host.sizingOptions = []
        addSubview(host.view)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func set(_ content: AnyView) {
        host.rootView = AnyView(
            content.frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] _ in self?.onResize() })
    }

    func height(width: CGFloat) -> CGFloat { host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height.rounded(.up) }

    override func layoutSubviews() {
        super.layoutSubviews()
        host.view.frame = bounds
    }

    /// Menus and sheets of the content need a controller around them.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, host.parent == nil, let parent = sequence(first: next, next: { $0?.next }).lazy.compactMap({ $0 as? UIViewController }).first else { return }
        parent.addChild(host)
        host.didMove(toParent: parent)
    }
}

/// Buttons above the keyboard for what is hard to type on it.
final class EditorBar: UIInputView {
    private weak var textView: NoteTextView?
    private var undoButton: UIButton?

    init(textView: NoteTextView) {
        self.textView = textView
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 56), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        let buttons = UIStackView(arrangedSubviews: [
            insertButton(),
            button("checkmark.circle", tr("Checkbox")) { $0.toggleCheckbox(at: $0.selectedRange.location) },
            button("list.bullet", tr("List")) { $0.toggleList() },
            button("bold", tr("Bold")) { $0.wrap(in: "**") },
            button("italic", tr("Italic")) { $0.wrap(in: "*") },
            button("link", tr("Link a note")) { $0.onLink() }
        ])
        let undo = button("arrow.uturn.backward", tr("Undo")) { $0.undoManager?.undo() }
        undoButton = undo
        buttons.addArrangedSubview(undo)
        buttons.addArrangedSubview(button("keyboard.chevron.compact.down", tr("Hide keyboard")) { $0.resignFirstResponder() })
        buttons.distribution = .fillEqually
        let surface = Self.surface()
        for view in [surface, buttons] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 10), view.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -10),
                view.topAnchor.constraint(equalTo: topAnchor, constant: 4), view.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6), view.heightAnchor.constraint(equalToConstant: 46)
            ])
        }
        update()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    private static func surface() -> UIView {
        let view: UIVisualEffectView
        if #available(iOS 26, *) {
            view = UIVisualEffectView(effect: UIGlassEffect())
            view.cornerConfiguration = .capsule()
        } else {
            view = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
            (view.layer.cornerRadius, view.clipsToBounds) = (23, true)
        }
        view.isUserInteractionEnabled = false
        return view
    }

    private func button(_ symbol: String, _ label: String, _ action: @escaping (NoteTextView) -> Void) -> UIButton {
        let button = UIButton(type: .system, primaryAction: UIAction { [weak self] _ in self?.textView.map(action) })
        button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)), for: .normal)
        (button.tintColor, button.accessibilityLabel) = (Theme.text, label)
        button.showsLargeContentViewer = true
        button.largeContentTitle = label
        button.addInteraction(UILargeContentViewerInteraction())
        return button
    }

    private func insertButton() -> UIButton {
        let add = button("plus", tr("Insert")) { _ in }
        add.showsMenuAsPrimaryAction = true
        // Asked for each time, because the language can change.
        add.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in done(self?.insertions ?? []) }])
        return add
    }

    private var insertions: [UIMenuElement] {
        let pictures = PictureSource.available.map { source in
            UIAction(title: source.title, image: UIImage(systemName: source.symbol)) { [weak self] _ in self?.textView?.onPicture(source) }
        }
        // Tasks, lists, links and pictures have a button of their own or are above.
        let components = Component.all().filter { !["task", "list", "link", "image"].contains($0.id) }.map { component in
            UIAction(title: component.title, image: UIImage(systemName: component.symbol)) { [weak self] _ in self?.textView?.insert(component) }
        }
        return [UIMenu(options: .displayInline, children: pictures), UIMenu(options: .displayInline, children: components)]
    }

    func update() { undoButton?.isEnabled = textView?.undoManager?.canUndo == true }
}

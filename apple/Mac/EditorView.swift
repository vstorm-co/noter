import AppKit
import SwiftUI

/// Commands from menus and buttons to the editor that is on screen.
@Observable
final class EditorProxy {
    @ObservationIgnored weak var textView: MarkdownTextView?
    /// The reader is moving down the note, so the buttons above it take less room.
    private(set) var readingDown = false
    @ObservationIgnored private var down = false
    @ObservationIgnored private var lastTop: CGFloat = 0
    /// Line of the text to show once the note is on screen, counted from 0.
    @ObservationIgnored var line: Int?

    func scrolled(to top: CGFloat) {
        // Small steps are ignored, or the bounce at the end of a note would move the buttons.
        guard top < 40 || abs(top - lastTop) > 6 else { return }
        let now = top >= 40 && top > lastTop
        lastTop = top
        guard now != down else { return }
        down = now
        // The text may be scrolled while SwiftUI is updating its views.
        Task { readingDown = down }
    }

    func toggleCheckbox() {
        guard let textView else { return }
        textView.toggleCheckbox(inLineAt: textView.selectedRange().location)
    }
    func wrap(_ mark: String) { textView?.wrapSelection(in: mark) }
    func insert(_ text: String) { textView?.insertText(text, replacementRange: textView?.selectedRange() ?? NSRange()) }
    func focus() { textView.map { _ = $0.window?.makeFirstResponder($0) } }
}

struct EditorView<Header: View, Footer: View>: NSViewRepresentable {
    let document: Document
    let proxy: EditorProxy
    let onChange: (String) -> Void
    let onOpen: (LinkTarget) -> Void
    let onAttach: (String, Data) -> Void
    let onRecord: () -> Void
    let picture: (LinkTarget, @escaping @MainActor () -> Void) -> NSImage?
    let completions: (String) -> [String]
    @ViewBuilder let header: () -> Header
    @ViewBuilder let footer: () -> Footer
    @AppStorage(Preference.textSize) var textSize = Double(MarkdownStyle.size)
    @AppStorage(Preference.lineWidth) var lineWidth = Double(EditorColumn.widest)

    func makeCoordinator() -> EditorCoordinator { EditorCoordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let view = context.coordinator.makeView()
        proxy.textView = context.coordinator.textView
        proxy.scrolled(to: 0)
        context.coordinator.onScroll = { [weak proxy] in proxy?.scrolled(to: $0) }
        update(context.coordinator)
        return view
    }

    func updateNSView(_ view: NSScrollView, context: Context) { update(context.coordinator) }

    private func update(_ coordinator: EditorCoordinator) {
        coordinator.onChange = onChange
        coordinator.textView.onOpen = onOpen
        coordinator.textView.onAttach = onAttach
        coordinator.textView.onRecord = onRecord
        coordinator.textView.completions = completions
        coordinator.picture = picture
        // Both follow the document on their own; building them again would cost time on every key.
        if !coordinator.isShowing(document) { coordinator.column.set(header: AnyView(header()), footer: AnyView(footer())) }
        coordinator.show(document.body, of: document)
        coordinator.column.set(textSize: textSize, lineWidth: lineWidth)
        if let line = proxy.line {
            proxy.line = nil
            coordinator.reveal(line: line)
        }
    }
}

final class EditorCoordinator: NSObject, NSTextViewDelegate, @preconcurrency NSLayoutManagerDelegate, @preconcurrency NSTextStorageDelegate {
    let textView: MarkdownTextView
    let column: EditorColumn
    private let layout = MarkdownLayoutManager()
    private let storage = NSTextStorage()
    private var shown: ObjectIdentifier?
    /// What the editor last reported, so its own change is recognised without comparing the whole note.
    private var reported = ""
    private var replacing = false
    var onChange: (String) -> Void = { _ in }
    var onScroll: (CGFloat) -> Void = { _ in }
    var picture: (LinkTarget, @escaping @MainActor () -> Void) -> NSImage? = { _, _ in nil }

    override init() {
        let container = NSTextContainer(size: NSSize(width: EditorColumn.widest, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        textView = MarkdownTextView(frame: .zero, textContainer: container)
        column = EditorColumn(textView: textView)
        super.init()
        storage.delegate = self
        layout.delegate = self
        layout.allowsNonContiguousLayout = true
        textView.delegate = self
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: EditorColumn.gutter, height: 0)
        textView.isRichText = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.drawsBackground = false
        // `CaretView` replaces the system caret, which some versions of macOS draw in a view of their own.
        textView.insertionPointColor = .clear
        textView.addSubview(textView.caret)
        textView.typingAttributes = MarkdownStyle.base
        // These would rewrite Markdown markers while typing.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.setAccessibilityLabel(tr("Note text"))
        textView.onFocus = { [weak self] in self?.updateActive() }
    }

    func makeView() -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = column
        column.follow(scroll.contentView)
        if #available(macOS 26, *) { EditorScroller.install(in: scroll) }
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        return scroll
    }

    @objc private func scrolled(_ note: Notification) { (note.object as? NSClipView).map { onScroll($0.bounds.minY) } }

    func isShowing(_ document: Document) -> Bool { shown == ObjectIdentifier(document) }

    /// Loads a note, or replaces its text after an outside change while keeping the caret.
    func show(_ text: String, of document: Document) {
        let isNew = shown != ObjectIdentifier(document)
        guard isNew || (text != reported && text != textView.string) else { return }
        shown = ObjectIdentifier(document)
        reported = text
        textView.slash.close()
        let caret = textView.selectedRange()
        replacing = true
        layout.active = NSRange(location: NSNotFound, length: 0)
        layout.revealedWidget = nil
        textView.string = text
        let location = isNew ? 0 : min(caret.location, (text as NSString).length)
        textView.setSelectedRange(NSRange(location: location, length: 0))
        textView.undoManager?.removeAllActions()
        replacing = false
        if isNew { column.scrollToTop() }
        updateActive()
        column.needsLayout = true
    }

    // MARK: Styling

    private var style: MarkdownStyle {
        MarkdownStyle { [weak self] target in
            guard let self else { return nil }
            return picture(target) { [weak self] in self?.restyleLines(naming: target) }
        }
    }

    func textStorage(_ storage: NSTextStorage, didProcessEditing edited: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int) {
        guard edited.contains(.editedCharacters) else { return }
        let text = storage.mutableString
        guard text.length > 0 else { return }
        if let moved = textView.renumbered { return moved.forEach { style.apply(to: storage, in: $0) } }
        // Blocks and headings also depend on the line before and after them.
        var lines = text.lineRange(for: range)
        if lines.location > 0 { lines = NSUnionRange(lines, text.lineRange(for: NSRange(location: lines.location - 1, length: 0))) }
        if NSMaxRange(lines) < text.length { lines = NSUnionRange(lines, text.lineRange(for: NSRange(location: NSMaxRange(lines), length: 0))) }
        let whole = NSRange(location: 0, length: text.length)
        // A changed fence decides how everything below it looks.
        let after = NSMaxRange(lines)
        let wasFenced = after < text.length && fenced(before: after, in: text)
        style.apply(to: storage, in: lines)
        // The line being written has its full height from the start, so the first letter does not move anything.
        if NSMaxRange(range) < text.length {
            let line = text.lineRange(for: NSRange(location: NSMaxRange(range), length: 0))
            if line.length == 1, storage.attribute(.block, at: line.location, effectiveRange: nil) == nil, !replacing {
                storage.addAttribute(.paragraphStyle, value: MarkdownStyle.plain, range: line)
            }
        }
        let now = storage.attribute(.fence, at: NSMaxRange(lines) - 1, effectiveRange: nil) as? Bool == true
        if after < text.length, wasFenced != now {
            style.apply(to: storage, in: NSRange(location: after, length: whole.length - after))
        }
    }

    /// How the first line after the edit was styled, before this edit.
    private func fenced(before location: Int, in text: NSString) -> Bool {
        let line = text.lineRange(for: NSRange(location: location, length: 0))
        let content = text.substring(with: line).drop { $0 == " " || $0 == "\t" }
        let state = storage.attribute(.fence, at: line.location, effectiveRange: nil) as? Bool == true
        return content.hasPrefix("```") || content.hasPrefix("~~~") ? !state : state
    }

    private func restyleLines(naming target: LinkTarget) {
        var lines: [NSRange] = []
        let text = storage.mutableString
        storage.enumerateAttribute(.target, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let found = value as? LinkTarget, found.name == target.name else { return }
            lines.append(text.lineRange(for: range))
        }
        storage.beginEditing()
        lines.forEach { style.apply(to: storage, in: $0) }
        storage.endEditing()
        column.needsLayout = true
    }

    // MARK: Hidden markers

    /// Shows the markers of the paragraph with the caret and hides the previous one's.
    private func updateActive() {
        let text = storage.mutableString
        let focused = textView.window?.firstResponder === textView
        let next = focused ? text.lineRange(for: textView.selectedRange()) : NSRange(location: NSNotFound, length: 0)
        var widget: NSRange?
        let caret = textView.selectedRange()
        if focused, caret.length == 0, caret.location > 0, caret.location < storage.length {
            var range = NSRange()
            let here = storage.attribute(.widget, at: caret.location, longestEffectiveRange: &range, in: next)
            if here != nil, caret.location > range.location { widget = range }
        }
        guard next != layout.active || widget != layout.revealedWidget else { return }
        let previous = layout.active
        layout.active = next
        layout.revealedWidget = widget
        for range in [previous, next] where range.location != NSNotFound {
            let valid = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
            guard valid.length > 0 else { continue }
            layout.invalidateGlyphs(forCharacterRange: valid, changeInLength: 0, actualCharacterRange: nil)
            layout.invalidateLayout(forCharacterRange: valid, actualCharacterRange: nil)
        }
        textView.needsDisplay = true
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !replacing else { return }
        updateActive()
        textView.refreshSlash()
    }

    /// Otherwise the line after a heading would start with the caret of a heading.
    func textView(_ view: NSTextView, shouldChangeTypingAttributes old: [String: Any], toAttributes new: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] { MarkdownStyle.base }

    func layoutManager(_ manager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>, properties: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes: UnsafePointer<Int>, font: NSFont, forGlyphRange range: NSRange) -> Int {
        var changed = false
        var result = Array(UnsafeBufferPointer(start: properties, count: range.length))
        // Most text has none of these attributes, and asking for each character is felt in long lists.
        var plainUntil = 0
        for i in 0..<range.length where characterIndexes[i] >= plainUntil {
            let at = characterIndexes[i]
            var (widget, date, marker) = (NSRange(), NSRange(), NSRange())
            let isWidget = storage.attribute(.widget, at: at, effectiveRange: &widget) != nil
            let label = storage.attribute(.date, at: at, effectiveRange: &date) as? FieldLabel
            let isDate = label != nil
            let isMarker = storage.attribute(.marker, at: at, effectiveRange: &marker) != nil
            if isWidget {
                guard layout.revealedWidget?.contains(at) != true else { continue }
                let isFirst = at == widget.location || storage.attribute(.widget, at: at - 1, effectiveRange: nil) == nil
                result[i] = isFirst ? .controlCharacter : .null
                changed = true
            } else if !isDate, !isMarker {
                plainUntil = min(NSMaxRange(widget), NSMaxRange(date), NSMaxRange(marker))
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
        guard changed else { return 0 }
        manager.setGlyphs(glyphs, properties: result, characterIndexes: characterIndexes, font: font, forGlyphRange: range)
        return range.length
    }

    private func startsLine(_ at: Int) -> Bool {
        at == 0 || storage.mutableString.character(at: at - 1) == 10
    }

    /// Hidden at the start of a line, with nothing drawn in its place.
    private func isHidden(_ at: Int) -> Bool {
        storage.attribute(.marker, at: at, effectiveRange: nil) != nil && startsLine(at) && !layout.active.contains(at)
    }

    func layoutManager(_ manager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction, forControlCharacterAt index: Int) -> NSLayoutManager.ControlCharacterAction {
        let drawn = storage.attribute(.widget, at: index, effectiveRange: nil) ?? storage.attribute(.date, at: index, effectiveRange: nil)
        return drawn == nil && !isHidden(index) ? action : .whitespace
    }

    func layoutManager(_ manager: NSLayoutManager, boundingBoxForControlGlyphAt glyph: Int, for container: NSTextContainer, proposedLineFragment proposed: NSRect, glyphPosition position: NSPoint, characterIndex index: Int) -> NSRect {
        let width = if let label = storage.attribute(.date, at: index, effectiveRange: nil) as? FieldLabel {
            MarkdownLayoutManager.dateWidth(label)
        } else {
            storage.attribute(.widget, at: index, effectiveRange: nil) == nil ? 0 : MarkdownStyle.widgetWidth
        }
        return NSRect(x: position.x, y: 0, width: width, height: proposed.height)
    }

    /// AppKit puts the extra height of a line above the text; half of it belongs below.
    func layoutManager(_ manager: NSLayoutManager, shouldSetLineFragmentRect rect: UnsafeMutablePointer<NSRect>, lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>, in container: NSTextContainer, forGlyphRange glyphs: NSRange) -> Bool {
        let at = manager.characterIndexForGlyph(at: glyphs.location)
        guard at < storage.length, let font = storage.attribute(.font, at: at, effectiveRange: nil) as? NSFont,
              let style = storage.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle else { return false }
        if storage.attribute(.picture, at: at, effectiveRange: nil) != nil, isHidden(at) {
            // Only the picture shows, so its hidden name takes no room.
            rect.pointee.size.height -= style.minimumLineHeight - 1
            used.pointee.size.height = 1
            baselineOffset.pointee = 1
            return true
        }
        if storage.mutableString.character(at: at) == 10 {
            // AppKit puts the baseline of an empty line lower than that of a line with letters, and the caret would show it.
            baselineOffset.pointee = manager.middleBaseline(of: font, height: style.minimumLineHeight)
            return true
        }
        let extra = style.minimumLineHeight - (font.ascender - font.descender)
        guard extra > 0 else { return false }
        baselineOffset.pointee -= extra / 2
        return true
    }

    // MARK: Changes

    func textDidChange(_ notification: Notification) {
        guard !replacing else { return }
        reported = textView.string
        onChange(reported)
        textView.openSlash()
        textView.refreshSlash()
        let caret = textView.selectedRange().location
        if caret >= 2, storage.mutableString.substring(with: NSRange(location: caret - 2, length: 2)) == "[[" {
            DispatchQueue.main.async { [weak textView] in textView?.suggestLinks() }
        }
    }
}

/// Title and properties, the text, then backlinks, in one scrolling column.
final class EditorColumn: NSView {
    static let gutter: CGFloat = 18
    static let widest: CGFloat = 580
    /// Longer notes are laid out as they scroll into view.
    private static let fullLayoutLimit = 60_000
    private let textView: MarkdownTextView
    private let header = SizingHost()
    private let footer = SizingHost()
    private var arranging = false
    private var lineWidth = EditorColumn.widest
    private var zoom: CGFloat = 1

    init(textView: MarkdownTextView) {
        self.textView = textView
        super.init(frame: .zero)
        for host in [header, footer] {
            host.onResize = { [weak self] in self?.needsLayout = true }
        }
        [header.view, textView, footer.view].forEach(addSubview)
        textView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: textView)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    /// When the focused view goes away, the focus is lost or lands on the title and selects it, so the next letter typed would
    /// rename the note. A note that appears lets go of that focus, and leaves any other alone.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in self?.releaseTitle() }
    }

    private func releaseTitle() {
        guard let window, let focused = window.firstResponder as? NSView, focused.isDescendant(of: header.view) else { return }
        window.makeFirstResponder(nil)
    }

    func follow(_ clip: NSClipView) {
        clip.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: clip)
    }

    @objc private func resized() { if !arranging { needsLayout = true } }

    func set(header: AnyView, footer: AnyView) {
        self.header.set(header)
        self.footer.set(footer)
        needsLayout = true
    }

    /// The text view is drawn larger, not laid out again, so headings, checkboxes and pictures keep their proportions.
    func set(textSize: CGFloat, lineWidth: CGFloat) {
        let zoom = textSize / MarkdownStyle.size
        guard zoom != self.zoom || lineWidth != self.lineWidth else { return }
        textView.scaleUnitSquare(to: NSSize(width: zoom / self.zoom, height: zoom / self.zoom))
        (self.zoom, self.lineWidth) = (zoom, lineWidth)
        needsLayout = true
    }

    func scrollToTop() { enclosingScrollView?.contentView.scroll(to: .zero) }

    override func layout() {
        super.layout()
        guard let clip = enclosingScrollView?.contentView, clip.bounds.width > 0, !arranging else { return }
        arranging = true
        defer { arranging = false }
        let width = clip.bounds.width
        let text = min(lineWidth * zoom, width - 88)
        let left = ((width - text) / 2).rounded()
        header.view.frame = NSRect(x: left, y: 60, width: text, height: header.height(width: text))
        let gutter = Self.gutter * zoom
        let wide = text + 2 * gutter
        if textView.frame.width != wide { textView.setFrameSize(NSSize(width: wide, height: textView.frame.height)) }
        textView.setFrameOrigin(NSPoint(x: left - gutter, y: header.view.frame.maxY + 14))
        if let storage = textView.textStorage, storage.length < Self.fullLayoutLimit, let container = textView.textContainer {
            textView.layoutManager?.ensureLayout(for: container)
        }
        textView.sizeToFit()
        footer.view.frame = NSRect(x: left, y: textView.frame.maxY + 28, width: text, height: footer.height(width: text))
        setFrameSize(NSSize(width: width, height: max(footer.view.frame.maxY + 80, clip.bounds.height)))
    }

    /// A click below the text puts the caret at its end.
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(textView)
        if convert(event.locationInWindow, from: nil).y > textView.frame.maxY {
            textView.setSelectedRange(NSRange(location: (textView.textStorage?.mutableString ?? "").length, length: 0))
        }
    }
}

/// SwiftUI content inside the scrolling column; reports when its height changes.
private final class SizingHost {
    private let controller = NSHostingController(rootView: AnyView(EmptyView()))
    var onResize: () -> Void = {}
    var view: NSView { controller.view }

    init() { controller.sizingOptions = [] }

    func set(_ content: AnyView) {
        controller.rootView = AnyView(
            content.frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] _ in self?.onResize() })
    }

    func height(width: CGFloat) -> CGFloat {
        controller.sizeThatFits(in: NSSize(width: width, height: .greatestFiniteMagnitude)).height
    }
}

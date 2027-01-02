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
        findCurrent()
        guard now != down else { return }
        down = now
        // The text may be scrolled while SwiftUI is updating its views.
        Task { readingDown = down }
    }

    @ObservationIgnored fileprivate var onFollow: (String?, TimeInterval) -> Void = { _, _ in }
    /// Marks what is being heard in the note on screen; nil when nothing is.
    func follow(_ recording: String?, at time: TimeInterval = 0) { onFollow(recording, time) }

    /// The headings of the note and the one being read, while the outline is on screen.
    private(set) var headings: [Heading] = []
    private(set) var current: Int?
    @ObservationIgnored var showsOutline = false { didSet { if !showsOutline { (headings, current) = ([], nil) } } }

    func readHeadings() {
        guard showsOutline, let textView else { return }
        let found = textView.engine.headings()
        if headings != found { headings = found }
        findCurrent()
    }

    private func findCurrent() {
        guard showsOutline, let textView, let layout = textView.layout, let container = textView.textContainer, textView.textStorage?.length ?? 0 > 0 else { return }
        // A heading a little below the edge is what the eyes are on.
        let top = textView.visibleRect.minY - textView.textContainerOrigin.y + 90
        let index = layout.characterIndexForGlyph(at: layout.glyphIndex(for: NSPoint(x: 0, y: top), in: container))
        let now = (headings.last { $0.id <= index } ?? headings.first)?.id
        if current != now { current = now }
    }

    func show(_ heading: Heading) { textView?.show(heading) }
    func toggleFold() { textView.map { $0.engine.toggleFold(at: $0.sectionStart) } }
    func foldAll() { textView?.engine.foldAll() }
    func unfoldAll() { textView?.engine.unfoldAll() }

    func toggleCheckbox() {
        guard let textView else { return }
        textView.toggleCheckbox(inLineAt: textView.selectedRange().location)
    }
    func wrap(_ mark: String) { textView?.wrapSelection(in: mark) }
    func insert(_ text: String) { textView?.insertText(text, replacementRange: textView?.selectedRange() ?? NSRange()) }
    func chooseFiles() { textView?.chooseFiles() }
    /// After a panel opened or closed, the title may hold a focus nobody gave it.
    func releaseTitle() {
        DispatchQueue.main.async { [weak self] in (self?.textView?.enclosingScrollView?.documentView as? EditorColumn)?.releaseTitle() }
    }
    func focus() { textView.map { _ = $0.window?.makeFirstResponder($0) } }
}

struct EditorView<Header: View, Footer: View>: NSViewRepresentable {
    let document: Document
    let proxy: EditorProxy
    let onChange: (String) -> Void
    let onOpen: (LinkTarget) -> Void
    let onAttach: (String, Data) -> Void
    let onFiles: ([URL]) async -> Void
    let onRecord: () -> Void
    let picture: (LinkTarget, @escaping @MainActor () -> Void) -> NSImage?
    let completions: (String) -> [String]
    @ViewBuilder let header: () -> Header
    @ViewBuilder let footer: () -> Footer
    @AppStorage(Preference.textSize) var textSize = Double(MarkdownStyle.size)
    @AppStorage(Preference.lineWidth) var lineWidth = Double(EditorColumn.widest)
    let textStyle = TextStyleSetting()
    let writingHelp = WritingHelpSetting()

    func makeCoordinator() -> EditorCoordinator { EditorCoordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let view = context.coordinator.makeView()
        proxy.textView = context.coordinator.textView
        proxy.scrolled(to: 0)
        proxy.onFollow = { [weak coordinator = context.coordinator] in coordinator?.follow($0, at: $1) }
        context.coordinator.onScroll = { [weak proxy] in proxy?.scrolled(to: $0) }
        update(context.coordinator)
        return view
    }

    func updateNSView(_ view: NSScrollView, context: Context) { update(context.coordinator) }

    private func update(_ coordinator: EditorCoordinator) {
        coordinator.onChange = onChange
        coordinator.textView.onOpen = onOpen
        coordinator.textView.onAttach = onAttach
        coordinator.textView.onFiles = { files in Task { await onFiles(files) } }
        coordinator.textView.onPromised = onFiles
        coordinator.textView.onRecord = onRecord
        coordinator.textView.completions = completions
        coordinator.engine.picture = picture
        // Both follow the document on their own; building them again would cost time on every key.
        if !coordinator.isShowing(document) { coordinator.column.set(header: AnyView(header()), footer: AnyView(footer())) }
        coordinator.set(style: textStyle.style)
        coordinator.set(help: writingHelp.help)
        coordinator.show(document.body, of: document)
        coordinator.column.set(textSize: textSize, lineWidth: lineWidth)
        if let line = proxy.line {
            proxy.line = nil
            coordinator.reveal(line: line)
        }
    }
}

/// What the Mac corrects while somebody writes. Off at first where it would rewrite Markdown signs.
struct WritingHelp: Equatable {
    var spelling = true
    var grammar = false
    var correction = false
    var replacements = false
    var quotes = false
    var dashes = false
    var dates = true
}

/// `WritingHelp` as it is saved, for views.
struct WritingHelpSetting: DynamicProperty {
    @AppStorage("checksSpelling") var spelling = true
    @AppStorage("checksGrammar") var grammar = false
    @AppStorage("correctsSpelling") var correction = false
    @AppStorage("replacesText") var replacements = false
    @AppStorage("smartQuotes") var quotes = false
    @AppStorage("smartDashes") var dashes = false
    @AppStorage(Preference.dateWords) var dates = true

    var help: WritingHelp { WritingHelp(spelling: spelling, grammar: grammar, correction: correction, replacements: replacements, quotes: quotes, dashes: dashes, dates: dates) }
}

final class EditorCoordinator: NSObject, NSTextViewDelegate {
    let textView: MarkdownTextView
    let column: EditorColumn
    let engine = MarkdownEngine(width: EditorColumn.widest)
    private var storage: NSTextStorage { engine.storage }
    private var shown: ObjectIdentifier?
    /// What the editor last reported, so its own change is recognised without comparing the whole note.
    private var reported = ""
    var onChange: (String) -> Void = { _ in }
    var onScroll: (CGFloat) -> Void = { _ in }

    override init() {
        textView = MarkdownTextView(engine: engine)
        column = EditorColumn(textView: textView)
        super.init()
        engine.renumbered = { [weak self] in self?.textView.renumbered }
        engine.onRestyle = { [weak self] in self?.column.needsLayout = true }
        column.onWidth = { [weak self] in self?.engine.fitTables() }
        engine.onMark = { [weak self] in self?.textView.needsDisplay = true }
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
        textView.typingAttributes = engine.look.base
        set(help: WritingHelp())
        textView.setAccessibilityLabel(tr("Note text"))
        textView.onFocus = { [weak self] in self?.updateActive() }
    }

    func set(style: TextStyle) {
        guard engine.look.style != style else { return }
        engine.set(look: MarkdownLook(scale: 1, style: style))
        (textView.look, textView.typingAttributes) = (engine.look, engine.look.base)
        textView.needsDisplay = true
        column.needsLayout = true
    }

    private var help: WritingHelp?

    /// Only a change in the settings is applied: the menu Edit can turn the same things on for a while.
    func set(help: WritingHelp) {
        guard self.help != help else { return }
        self.help = help
        textView.isContinuousSpellCheckingEnabled = help.spelling
        textView.isGrammarCheckingEnabled = help.grammar
        textView.isAutomaticSpellingCorrectionEnabled = help.correction
        textView.isAutomaticTextReplacementEnabled = help.replacements
        textView.isAutomaticQuoteSubstitutionEnabled = help.quotes
        textView.isAutomaticDashSubstitutionEnabled = help.dashes
        textView.writesDates = help.dates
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
        let old = reported
        shown = ObjectIdentifier(document)
        reported = text
        textView.slash.close()
        let (caret, folded) = (textView.selectedRange(), isNew ? [] : engine.foldedLines)
        engine.replacing = true
        engine.forgetCaret()
        engine.prepare(for: text)
        textView.string = text
        engine.fold(lines: folded)
        let location = isNew ? 0 : min(caret.location, (text as NSString).length)
        textView.setSelectedRange(NSRange(location: location, length: 0))
        textView.undoManager?.removeAllActions()
        engine.replacing = false
        if isNew { column.scrollToTop() } else { engine.showFresh(since: old) }
        updateActive()
        column.needsLayout = true
    }

    /// The text moves along only when the last thing said was on screen: the reader may be looking at something else.
    func follow(_ recording: String?, at time: TimeInterval) {
        let last = engine.layout.spoken.flatMap(area)
        guard let paragraph = engine.follow(recording, at: time), let next = area(of: paragraph) else { return }
        let seen = textView.visibleRect
        guard let last, seen.intersects(last), !seen.contains(next.insetBy(dx: 0, dy: -40).intersection(textView.bounds)) else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.24
            context.allowsImplicitAnimation = true
            textView.scrollToVisible(next.insetBy(dx: 0, dy: -120))
        }
    }

    private func area(of characters: NSRange) -> NSRect? {
        guard NSMaxRange(characters) <= storage.length else { return nil }
        let glyphs = engine.layout.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
        return engine.layout.boundingRect(forGlyphRange: glyphs, in: engine.container).offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
    }

    // MARK: Hidden markers

    private func updateActive() {
        let focused = textView.window?.firstResponder === textView
        if engine.updateActive(caret: textView.selectedRange(), focused: focused) { textView.needsDisplay = true }
    }

    func textView(_ view: NSTextView, willChangeSelectionFromCharacterRange old: NSRange, toCharacterRange new: NSRange) -> NSRange {
        guard !engine.replacing else { return new }
        return engine.pastSeparator(from: old, to: engine.outsideFolds(from: old, to: new, byKey: NSApp.currentEvent?.type == .keyDown))
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !engine.replacing else { return }
        updateActive()
        textView.refreshSlash()
    }

    /// Otherwise the line after a heading would start with the caret of a heading.
    func textView(_ view: NSTextView, shouldChangeTypingAttributes old: [String: Any], toAttributes new: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] { engine.look.base }

    // MARK: Changes

    func textDidChange(_ notification: Notification) {
        guard !engine.replacing else { return }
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
    var onWidth: () -> Void = {}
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

    func releaseTitle() {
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
        onWidth()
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

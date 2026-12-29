import Accessibility
import AppKit
import Combine
import SwiftUI

extension Preference {
    static let caretWidth = "caretWidth"
    static let caretColor = "caretColor"
    static let caretBlinks = "caretBlinks"
}

enum CaretWidth: Int, CaseIterable, Identifiable {
    case thin = 1, regular, thick
    var id: Int { rawValue }
    var name: String {
        switch self {
        case .thin: tr("Thin")
        case .regular: tr("Regular")
        case .thick: tr("Thick")
        }
    }
}

enum CaretColor: String, CaseIterable, Identifiable {
    case blue, text, gray
    var id: String { rawValue }
    var name: String {
        switch self {
        case .blue: tr("Blue")
        case .text: tr("Same as text")
        case .gray: tr("Gray")
        }
    }
    var color: NSColor {
        switch self {
        case .blue: Theme.accent
        case .text: Theme.text
        case .gray: Theme.ring
        }
    }
}

struct CaretLook: Equatable {
    var width = CaretWidth.regular
    var color = CaretColor.blue
    var blinks = true

    static var systemStopsBlinking: Bool {
        if #available(macOS 15, *) { AccessibilitySettings.prefersNonBlinkingTextInsertionIndicator } else { false }
    }

    static var current: Self {
        let defaults = UserDefaults.standard
        let standard = Self()
        return Self(
            width: CaretWidth(rawValue: defaults.integer(forKey: Preference.caretWidth)) ?? standard.width,
            color: defaults.string(forKey: Preference.caretColor).flatMap(CaretColor.init) ?? standard.color,
            blinks: (defaults.object(forKey: Preference.caretBlinks) as? Bool ?? standard.blinks) && !systemStopsBlinking)
    }

    /// One height for a font, whatever the height of the line: the letters with their tails, and a point above and below.
    static func rect(x: CGFloat, baseline: CGFloat, size: CGFloat, width: CGFloat) -> NSRect {
        let font = NSFont.systemFont(ofSize: size)
        return NSRect(x: x - width / 2, y: baseline - font.ascender - 1, width: width, height: (font.ascender - font.descender).rounded(.up) + 2)
    }
}

/// The caret as a view of its own. AppKit draws one as tall as the line, and `NSTextInsertionIndicator` has a fixed width.
final class CaretView: NSView {
    private(set) var look = CaretLook.current
    private var changes: Set<AnyCancellable> = []

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(false)
        var names = [UserDefaults.didChangeNotification]
        if #available(macOS 15, *) { names.append(AccessibilitySettings.prefersNonBlinkingTextInsertionIndicatorDidChangeNotification) }
        for name in names {
            // Settings can change on any thread.
            NotificationCenter.default.publisher(for: name).receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.follow(.current) }.store(in: &changes)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    private func follow(_ new: CaretLook) {
        guard new != look else { return }
        look = new
        needsDisplay = true
        superview?.needsLayout = true
        blink()
    }

    func show(at rect: NSRect) {
        guard isHidden || rect != frame else { return }
        frame = rect
        isHidden = false
        blink()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        blink()
    }

    /// Starts again after every move, so the caret does not disappear while someone types.
    private func blink() {
        layer?.removeAnimation(forKey: "blink")
        guard look.blinks else { return }
        let blink = CAKeyframeAnimation(keyPath: "opacity")
        blink.values = [1, 1, 0, 0, 1]
        blink.keyTimes = [0, 0.5, 0.62, 0.88, 1]
        blink.duration = 1.1
        blink.repeatCount = .infinity
        blink.isRemovedOnCompletion = false
        layer?.add(blink, forKey: "blink")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = look.color.color.cgColor
        layer?.cornerRadius = CGFloat(look.width.rawValue) / 2
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension NSLayoutManager {
    /// The baseline that leaves the same room above and below the letters of a line.
    func middleBaseline(of font: NSFont, height: CGFloat) -> CGFloat {
        height - defaultLineHeight(for: font) + defaultBaselineOffset(for: font) - (height - (font.ascender - font.descender)) / 2
    }
}

/// A text view with `CaretView` in place of the system caret.
class CaretTextView: NSTextView {
    let caret = CaretView()
    /// Where dragged text or files will land.
    private(set) var dropLocation: Int? { didSet { if dropLocation != oldValue { needsLayout = true } } }

    override func viewWillMove(toWindow new: NSWindow?) {
        super.viewWillMove(toWindow: new)
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.removeObserver(self, name: name, object: window)
            if let new { NotificationCenter.default.addObserver(self, selector: #selector(keyWindowChanged), name: name, object: new) }
        }
    }

    @objc private func keyWindowChanged() { needsLayout = true }

    /// AppKit calls this after every change of the caret and of the focus.
    override func updateInsertionPointStateAndRestartTimer(_ restart: Bool) {
        super.updateInsertionPointStateAndRestartTimer(restart)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        placeCaret()
    }

    /// Text that moves without the caret, such as a changed line above it, is only drawn again.
    override func viewWillDraw() {
        super.viewWillDraw()
        placeCaret()
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {}

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { followDrag(sender, super.draggingEntered(sender)) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { followDrag(sender, super.draggingUpdated(sender)) }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        super.draggingExited(sender)
        dropLocation = nil
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        super.draggingEnded(sender)
        dropLocation = nil
    }

    private func followDrag(_ drag: NSDraggingInfo, _ operation: NSDragOperation) -> NSDragOperation {
        dropLocation = operation.isEmpty ? nil : characterIndexForInsertion(at: convert(drag.draggingLocation, from: nil))
        return operation
    }

    /// The caret before the character at `location`, in the coordinates of this view.
    func caretRect(at location: Int, affinity: NSSelectionAffinity = .upstream) -> NSRect? {
        guard let layout = layoutManager, let container = textContainer, let storage = textStorage else { return nil }
        let text = storage.mutableString
        guard location <= text.length else { return nil }
        // The place of a line is a guess until everything above it on the screen is laid out. Drawing needs that anyway.
        layout.ensureLayout(forBoundingRect: visibleRect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y), in: container)
        let line = text.lineRange(for: NSRange(location: location, length: 0))
        var size = MarkdownStyle.size
        var (x, baseline): (CGFloat, CGFloat)
        if line.length == 0 {
            // Nothing is here yet, so this is where the first letter will stand.
            if location > 0 { layout.ensureLayout(forCharacterRange: NSRange(location: location - 1, length: 1)) }
            let rest = layout.extraLineFragmentRect
            (x, baseline) = (rest.minX, rest.minY + layout.middleBaseline(of: .systemFont(ofSize: size), height: MarkdownStyle.lineHeight))
        } else {
            // Small text, as in code, keeps the usual caret; only headings are larger.
            if let font = storage.attribute(.font, at: line.location, effectiveRange: nil) as? NSFont { size = max(size, font.pointSize) }
            let isAfter = location == text.length || (location > line.location && affinity == .upstream)
            let glyph = layout.glyphIndexForCharacter(at: isAfter ? location - 1 : location)
            var row = NSRange()
            let rect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &row)
            baseline = rect.minY + layout.location(forGlyphAt: row.location).y
            let isLast = isAfter && glyph == NSMaxRange(row) - 1 && location < NSMaxRange(line)
            if !isAfter, glyph == row.location {
                x = rect.minX + layout.location(forGlyphAt: glyph).x
            } else if isLast {
                // Where a line wraps, the end of one row and the start of the next are the same place in the text.
                x = min(layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).maxX, rect.maxX)
            } else {
                let place = NSRange(location: location, length: 0)
                var count = 0
                guard let found = layout.rectArray(forCharacterRange: place, withinSelectedCharacterRange: place, in: container, rectCount: &count), count > 0 else { return nil }
                x = found[0].minX
            }
        }
        let rect = CaretLook.rect(x: textContainerOrigin.x + x, baseline: textContainerOrigin.y + baseline, size: size, width: CGFloat(caret.look.width.rawValue))
        let scale = window?.backingScaleFactor ?? 2
        return NSRect(x: (rect.minX * scale).rounded() / scale, y: (rect.minY * scale).rounded() / scale, width: rect.width, height: rect.height)
    }

    /// Runs just before drawing, so the text and the caret change in the same frame and the layout is done once.
    private func placeCaret() {
        let selection = selectedRange()
        let writes = selection.length == 0 && isEditable && window?.isKeyWindow == true && window?.firstResponder === self
        guard dropLocation != nil || writes, let rect = caretRect(at: dropLocation ?? selection.location, affinity: selectionAffinity) else {
            caret.isHidden = true
            return
        }
        caret.show(at: rect)
    }
}

struct CaretSettings: View {
    @AppStorage(Preference.caretWidth) private var width = CaretWidth.regular.rawValue
    @AppStorage(Preference.caretColor) private var color = CaretColor.blue.rawValue
    @AppStorage(Preference.caretBlinks) private var blinks = true

    var body: some View {
        Section(tr("Text cursor")) {
            HStack(spacing: 1) {
                Text(tr("This is how you write")).font(.system(size: MarkdownStyle.size))
                CaretPreview().frame(width: CGFloat(width), height: CaretLook.rect(x: 0, baseline: 0, size: MarkdownStyle.size, width: 1).height)
            }
            .frame(maxWidth: .infinity, minHeight: 30).accessibilityHidden(true)
            Picker(tr("Thickness"), selection: $width) { ForEach(CaretWidth.allCases) { Text($0.name).tag($0.rawValue) } }
            Picker(tr("Color"), selection: $color) { ForEach(CaretColor.allCases) { Text($0.name).tag($0.rawValue) } }
            Toggle(tr("Blinking"), isOn: $blinks).disabled(CaretLook.systemStopsBlinking)
            if CaretLook.systemStopsBlinking { Text(tr("The system is set to a cursor that does not blink.")).foregroundStyle(.secondary) }
        }
    }
}

private struct CaretPreview: NSViewRepresentable {
    func makeNSView(context: Context) -> CaretView { CaretView() }
    func updateNSView(_ view: CaretView, context: Context) {}
}

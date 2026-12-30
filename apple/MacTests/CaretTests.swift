import AppKit
import SwiftUI
import Testing
@testable import Noter

private final class KeyWindow: NSWindow {
    var isKey = true
    override var isKeyWindow: Bool { isKey }
}

/// These change settings of the whole app, so they run one at a time.
@Suite(.serialized) struct CaretTests {
    private func editor(_ text: String) -> (MarkdownTextView, KeyWindow, EditorCoordinator) {
        let coordinator = EditorCoordinator()
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = coordinator.makeView()
        coordinator.column.set(header: AnyView(Text("a")), footer: AnyView(Text("b")))
        coordinator.show(text, of: Document(path: "a.md", text: text))
        window.makeFirstResponder(coordinator.textView)
        settle(window)
        return (coordinator.textView, window, coordinator)
    }

    private func settle(_ window: NSWindow) {
        RunLoop.main.run(mode: .default, before: .distantPast)
        window.layoutIfNeeded()
        window.displayIfNeeded()
    }

    private func drawn(_ view: MarkdownTextView, _ window: NSWindow, at location: Int) -> NSRect {
        view.setSelectedRange(NSRange(location: location, length: 0))
        settle(window)
        return view.caret.frame
    }

    private func type(_ text: String, in view: MarkdownTextView, _ window: NSWindow) {
        view.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        settle(window)
    }

    private func baseline(_ view: MarkdownTextView, at location: Int) throws -> CGFloat {
        let layout = try #require(view.layout)
        let glyph = layout.glyphIndexForCharacter(at: location)
        return view.textContainerOrigin.y + layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + layout.location(forGlyphAt: glyph).y
    }

    @Test func heightIsTheSameInEveryLine() throws {
        let long = String(repeating: "długi wiersz ", count: 20)
        let text = "tekst\n\n- punkt\n- [ ] zadanie\n1. numer\n> cytat\n```\nkod\n\n```\n| a | b |\n\(long)\n📅 emoji\n### Mały\n"
        let (view, window, _) = editor(text)
        let height = CaretLook.rect(x: 0, baseline: 0, size: MarkdownStyle.size, width: 1).height
        #expect((19...22).contains(height))
        for location in 0...(text as NSString).length {
            view.setSelectedRange(NSRange(location: location, length: 0))
            guard view.selectedRange().location == location else { continue }
            #expect(drawn(view, window, at: location).height == height, "\(location)")
            #expect(!view.caret.isHidden)
        }
    }

    @Test func standsOnTheBaselineOfTheText() throws {
        let text = "tekst\n- punkt\n- [ ] zadanie\n1. numer\n> cytat\n# Tytuł\n\(String(repeating: "długi wiersz ", count: 20))\nkoniec"
        let (view, window, _) = editor(text)
        let ns = text as NSString
        for word in ["tekst", "punkt", "zadanie", "numer", "cytat", "Tytuł", "koniec"] {
            let place = ns.range(of: word)
            let size: CGFloat = word == "Tytuł" ? 22 : MarkdownStyle.size
            for location in [place.location + 1, NSMaxRange(place)] {
                let caret = drawn(view, window, at: location)
                let expected = CaretLook.rect(x: 0, baseline: try baseline(view, at: place.location), size: size, width: 2)
                #expect(abs(caret.minY - expected.minY) <= 0.5, "\(word) \(location)")
                #expect(caret.height == expected.height, "\(word)")
            }
        }
    }

    /// The first letter moves the caret to the right and nothing else.
    @Test func firstLetterLeavesTheCaretInItsLine() {
        for (start, at) in [
            ("", 0), ("tekst\n", 6), ("- punkt\n- ", 10), ("- [ ] zadanie\n- [ ] ", 20), ("1. raz\n2. ", 10), ("# ", 2), ("## ", 3), ("# Tytuł\n", 8), ("- punkt\n", 8),
        ] {
            let (view, window, _) = editor(start)
            let empty = drawn(view, window, at: at)
            type("a", in: view, window)
            #expect(view.caret.frame.minY == empty.minY && view.caret.frame.height == empty.height, "\(start)")
            #expect(view.caret.frame.minX > empty.minX, "\(start)")
        }
    }

    @Test func returnKeepsTheSize() {
        for (start, rest) in [("tekst", ""), ("tekst", "\n\nkoniec\n"), ("- punkt", ""), ("1. raz", "\n2. dwa\n"), ("- [ ] raz", "\n- [ ] dwa"), ("```\nkod", "\n```\n")] {
            let (view, window, _) = editor(start + rest)
            let before = drawn(view, window, at: (start as NSString).length)
            view.insertNewline(nil)
            settle(window)
            let after = view.caret.frame
            #expect(after.height == before.height && after.minY > before.minY, "\(start)")
            type("a", in: view, window)
            #expect(view.caret.frame.minY == after.minY, "\(start)")
        }
    }

    @Test func emptyLineBetweenParagraphsHoldsTheCaretInItsMiddle() throws {
        let (view, window, _) = editor("raz\n\ndwa\n")
        let caret = drawn(view, window, at: 4)
        let layout = try #require(view.layout)
        let line = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: 4), effectiveRange: nil)
        #expect(line.height == MarkdownStyle.gap)
        #expect(abs(caret.midY - view.textContainerOrigin.y - line.midY) <= 1)
    }

    @Test func wrappedLinesKeepBothSidesOfTheBreak() throws {
        let (view, window, _) = editor(String(repeating: "długi wiersz ", count: 20))
        let layout = try #require(view.layout)
        var row = NSRange()
        _ = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: &row)
        let at = layout.characterIndexForGlyph(at: NSMaxRange(row))
        let end = try #require(view.caretRect(at: at, affinity: .upstream)), start = try #require(view.caretRect(at: at, affinity: .downstream))
        #expect(start.minY - end.minY == MarkdownStyle.lineHeight)
        #expect(start.midX == view.textContainerOrigin.x && end.minX > 200)
        #expect(start.height == end.height)
        _ = window
    }

    @Test func followsTextThatMovesAboveIt() {
        let (view, window, _) = editor("raz\ndwa\ntrzy\n")
        let before = drawn(view, window, at: 9)
        view.textStorage?.replaceCharacters(in: NSRange(location: 3, length: 0), with: "\nnowy")
        view.setSelectedRange(NSRange(location: 14, length: 0))
        settle(window)
        #expect(view.caret.frame == before.offsetBy(dx: 0, dy: MarkdownStyle.lineHeight))
    }

    /// The line the caret leaves is laid out again, and until then AppKit only guesses its height.
    @Test func movingBetweenLinesLandsAtOnceInTheRightPlace() throws {
        let (view, window, _) = editor("# Tytuł\n**raz**\n\n- [ ] dwa\n1. trzy\n\nkoniec\n")
        for step in 0..<14 {
            step < 7 ? view.moveDown(nil) : view.moveUp(nil)
            window.displayIfNeeded()
            let shown = view.caret.frame
            view.layoutManager?.ensureLayout(for: try #require(view.textContainer))
            #expect(shown == view.caretRect(at: view.selectedRange().location, affinity: view.selectionAffinity), "\(step)")
        }
    }

    @Test func hidesWhenThereIsNothingToWriteInto() {
        let (view, window, _) = editor("raz dwa")
        #expect(!view.caret.isHidden)
        view.setSelectedRange(NSRange(location: 0, length: 3))
        settle(window)
        #expect(view.caret.isHidden)
        view.setSelectedRange(NSRange(location: 1, length: 0))
        settle(window)
        #expect(!view.caret.isHidden)
        window.isKey = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        settle(window)
        #expect(view.caret.isHidden)
        window.isKey = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        settle(window)
        #expect(!view.caret.isHidden)
        window.makeFirstResponder(nil)
        settle(window)
        #expect(view.caret.isHidden)
    }

    @Test func staysInTheTextOfAnInputMethod() {
        let (view, window, _) = editor("raz ")
        let before = drawn(view, window, at: 4)
        view.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        settle(window)
        #expect(!view.caret.isHidden && view.caret.frame.minX > before.minX)
        #expect(view.caret.frame.height == before.height && view.caret.frame.minY == before.minY)
    }

    @Test func settingsApplyAtOnce() async throws {
        let defaults = UserDefaults.standard
        let keys = [Preference.caretWidth, Preference.caretColor, Preference.caretBlinks]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        keys.forEach(defaults.removeObject)
        #expect(CaretLook.current == CaretLook(blinks: !CaretLook.systemStopsBlinking))

        let (view, window, _) = editor("raz")
        let before = drawn(view, window, at: 2)
        #expect(before.width == 2)
        defaults.set(CaretWidth.thick.rawValue, forKey: Preference.caretWidth)
        defaults.set(CaretColor.text.rawValue, forKey: Preference.caretColor)
        defaults.set(false, forKey: Preference.caretBlinks)
        var expected: CGColor?
        view.effectiveAppearance.performAsCurrentDrawingAppearance { expected = Theme.text.cgColor }
        // The color reaches the layer with the next drawing, which other tests can delay.
        for _ in 0..<50 where view.caret.layer?.backgroundColor != expected {
            try await Task.sleep(for: .milliseconds(20))
            settle(window)
        }
        // An odd width cannot keep its middle on a screen with one pixel per point.
        let onePixel = 1 / window.backingScaleFactor
        #expect(view.caret.look == CaretLook(width: .thick, color: .text, blinks: false))
        #expect(view.caret.frame.width == 3 && abs(view.caret.frame.midX - before.midX) <= onePixel / 2 && view.caret.frame.height == before.height)
        #expect(view.caret.layer?.animation(forKey: "blink") == nil)
        #expect(view.caret.layer?.backgroundColor == expected)
    }

    @Test func showsWhereDraggedTextWillLand() {
        let (view, window, _) = editor("raz dwa\ntrzy")
        view.setSelectedRange(NSRange(location: 0, length: 3))
        let target = view.caretRect(at: 10)!
        let drag = Drag(window: window, at: view.convert(NSPoint(x: target.midX, y: target.midY), to: nil))
        #expect(!view.draggingEntered(drag).isEmpty)
        settle(window)
        #expect(!view.caret.isHidden)
        #expect(view.caret.frame == target)
        view.draggingExited(drag)
        settle(window)
        #expect(view.caret.isHidden)
    }
}

private final class Drag: NSObject, NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingLocation: NSPoint
    let draggingPasteboard = NSPasteboard.withUniqueName()
    let draggingSourceOperationMask = NSDragOperation.copy
    let draggingSequenceNumber = 1
    let draggingSource: Any? = nil
    let draggedImage: NSImage? = nil
    let springLoadingHighlight = NSSpringLoadingHighlight.none
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1

    init(window: NSWindow, at location: NSPoint) {
        (draggingDestinationWindow, draggingLocation) = (window, location)
        super.init()
        draggingPasteboard.setString("tekst", forType: .string)
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

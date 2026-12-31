import AppKit
import SwiftUI
import Testing
@testable import Noter

struct SettingsTests {
    private let text = String(repeating: "To jest dość długi wiersz, który nie mieści się w jednej linii wąskiej kolumny tekstu. ", count: 40)

    private func editor(_ text: String) -> (EditorCoordinator, NSScrollView, NSWindow) {
        let coordinator = EditorCoordinator()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = coordinator.makeView()
        window.contentView = scroll
        coordinator.show(text, of: Document(path: "a.md", text: text))
        window.layoutIfNeeded()
        return (coordinator, scroll, window)
    }

    @Test func textSizeEnlargesTheTextWithoutBreakingLinesElsewhere() throws {
        let (coordinator, _, window) = editor(text)
        let view = coordinator.textView
        let layout = try #require(view.layout)
        let used = { layout.usedRect(for: view.textContainer!) }
        let (frame, text) = (view.frame, used())
        coordinator.column.set(textSize: 20, lineWidth: EditorColumn.widest)
        window.layoutIfNeeded()
        #expect(abs(view.frame.width - frame.width * 1.25) < 1)
        #expect(abs(view.frame.height - frame.height * 1.25) < 1)
        #expect(used() == text)
        #expect(coordinator.column.frame.height >= view.frame.maxY)
        coordinator.column.set(textSize: 16, lineWidth: EditorColumn.widest)
        window.layoutIfNeeded()
        #expect(abs(view.frame.width - frame.width) < 1)
        #expect(abs(view.frame.height - frame.height) < 1)
    }

    /// Typing makes the text view measure itself again.
    @Test func typingInEnlargedTextKeepsItsSize() {
        let (coordinator, _, window) = editor("raz\n")
        let view = coordinator.textView
        coordinator.column.set(textSize: 20, lineWidth: EditorColumn.widest)
        window.layoutIfNeeded()
        let before = view.frame
        for _ in 0..<20 { view.insertText("wiersz\n", replacementRange: NSRange(location: 0, length: 0)) }
        window.layoutIfNeeded()
        #expect(abs(view.frame.width - before.width) < 1)
        #expect(abs(view.frame.height - before.height - 20 * MarkdownStyle.lineHeight * 1.25) < 2)
        #expect(view.textContainer?.size.width == EditorColumn.widest)
    }

    @Test func lineWidthMovesTheEndOfTheLine() {
        let (coordinator, _, window) = editor(text)
        coordinator.column.set(textSize: 16, lineWidth: 480)
        window.layoutIfNeeded()
        #expect(coordinator.textView.textContainer?.size.width == 480)
        coordinator.column.set(textSize: 16, lineWidth: 760)
        window.layoutIfNeeded()
        #expect(coordinator.textView.textContainer?.size.width == 760)
    }

    /// The space for a picture is reserved before the width of the column is known.
    @Test func picturesDoNotOutgrowTheirSpaceInAWideColumn() {
        let image = NSImage(size: NSSize(width: 2000, height: 1000))
        #expect(MarkdownStyle.pictureSize(image, width: 760) == MarkdownStyle.pictureSize(image))
        #expect(MarkdownStyle.pictureSize(image, width: 480).width == 480)
    }

    @Test func themeFollowsTheSystemUnlessChosen() {
        #expect(Preference.colorScheme("system") == nil)
        #expect(Preference.colorScheme("light") == .light)
        #expect(Preference.colorScheme("dark") == .dark)
    }

    @Test func windowButtonsSitInsideTheSidebar() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentView = NSHostingView(rootView: Color.clear.ignoresSafeArea().background(TallTitleBar()))
        for size in [NSSize(width: 900, height: 600), NSSize(width: 1300, height: 820)] {
            window.setContentSize(size)
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
            let close = try #require(window.standardWindowButton(.closeButton)), zoom = try #require(window.standardWindowButton(.zoomButton))
            let frame = close.convert(close.bounds, to: nil)
            #expect(window.frame.height - frame.maxY > 14)
            #expect(frame.minX > 14)
            #expect(zoom.convert(zoom.bounds, to: nil).minX - frame.minX > 30)
            // They have to be where clicks reach them.
            #expect(window.contentView?.superview?.hitTest(NSPoint(x: frame.midX, y: frame.midY))?.isDescendant(of: close) == true)
        }
    }

    /// A layer of the system over the list once took these clicks, while pressing the buttons through accessibility worked.
    @Test func buttonsAtTheTopOfTheWindowTakeClicks() async throws {
        try await withVault(["A.md": "a\n", "B.md": "b\n"]) { model, _ in
            await model.show("A.md")
            model.place = .all
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 860), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.contentView = NSHostingView(rootView: MainView(model: model))
            window.orderBack(nil)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(600))
            window.layoutIfNeeded()
            window.displayIfNeeded()
            // One click each. Only its effect may take longer while other tests keep the computer busy.
            @MainActor func click(_ x: CGFloat, _ y: CGFloat, until done: () -> Bool) async throws {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let place = NSPoint(x: x, y: window.frame.height - y), number = window.windowNumber
                    let event = try #require(NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                               windowNumber: number, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                    NSApp.postEvent(event, atStart: false)
                }
                for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(20)) }
            }
            // A window on a small screen, as in CI, is narrower than asked for.
            try await click(window.frame.width - 98, 26) { model.panel == .history }
            #expect(model.panel == .history, "\(window.frame)")
            model.panel = nil
            try await Task.sleep(for: .milliseconds(500))
            try await click(426, 26) { model.paletteOpen }
            #expect(model.paletteOpen)
        }
    }

    /// The words typed next once went into the title of the note, with all of it selected.
    @Test func aPanelNeverLeavesTheKeyboardInTheTitle() async throws {
        try await withVault(["A.md": "a\n"]) { model, _ in
            await model.show("A.md")
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 860), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: MainView(model: model))
            window.makeKeyAndOrderFront(nil)
            defer { window.close() }
            @MainActor func field(_ view: NSView, _ hint: String) -> NSTextField? {
                if let field = view as? NSTextField, field.placeholderString == hint || field.placeholderAttributedString?.string == hint { return field }
                return view.subviews.lazy.compactMap { field($0, hint) }.first
            }
            @MainActor func typesInto() -> NSTextField? { (window.firstResponder as? NSTextView)?.delegate as? NSTextField }
            let content = try #require(window.contentView)
            try await Task.sleep(for: .milliseconds(600))
            let title = try #require(field(content, tr("Title")))
            // AppKit does this when the view with the keyboard goes away, as with the button that closes a panel.
            window.makeFirstResponder(title)
            #expect(typesInto() === title)
            model.panel = .terminal
            try await Task.sleep(for: .milliseconds(700))
            #expect(typesInto() == nil)
        }
    }

    /// The system would fade the text under the title bar, which leaves the glass buttons with nothing behind them.
    @Test func scrollBarFollowsTheNoteWithoutTheSystemOne() throws {
        guard #available(macOS 26, *) else { return }
        let (_, scroll, window) = editor(String(repeating: "wiersz\n", count: 300))
        #expect(!scroll.hasVerticalScroller)
        let bar = try #require(scroll.subviews.compactMap { $0 as? EditorScroller }.first)
        let end = try #require(scroll.documentView).frame.height - scroll.contentView.bounds.height
        scroll.contentView.scroll(to: NSPoint(x: 0, y: end / 2))
        window.layoutIfNeeded()
        #expect(!bar.isHidden)
        #expect(abs(bar.doubleValue - 0.5) < 0.01)
        bar.doubleValue = 1
        _ = bar.sendAction(bar.action, to: bar.target)
        #expect(abs(scroll.contentView.bounds.minY - end) < 1)
    }

    @Test func closingSettingsGoesBackToTheSamePlace() {
        let model = AppModel()
        model.place = .today
        model.openSettings()
        model.openSettings()
        #expect(model.place == .settings && !model.place.hasList)
        model.closeSettings()
        #expect(model.place == .today)
    }

    @Test func sidebarPartsAreKeptOneByOne() {
        var parts = SidebarParts()
        parts[.tags] = true
        parts[.boards] = true
        parts[.boards] = false
        #expect(SidebarPart.allCases.filter { SidebarParts(rawValue: parts.rawValue)[$0] } == [.tags])
    }
}

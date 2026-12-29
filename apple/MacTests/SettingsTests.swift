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

    @Test func windowButtonsSitInsideTheSidebar() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentView = NSHostingView(rootView: Color.clear.ignoresSafeArea().background(TallTitleBar()))
        window.layoutIfNeeded()
        let close = try #require(window.standardWindowButton(.closeButton))
        let frame = close.convert(close.bounds, to: nil)
        #expect(window.frame.height - frame.maxY > 14)
        #expect(frame.minX > 14)
        // The empty toolbar must not take clicks from the buttons drawn under it.
        let hit = window.contentView?.superview?.hitTest(NSPoint(x: 850, y: 574))
        #expect(hit?.isDescendant(of: window.contentView!) == true)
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

    @Test func everySettingsTabHasItsOwnName() async throws {
        let menu = try #require(NSApp.mainMenu?.items.first?.submenu)
        let settings = try #require(menu.items.firstIndex { $0.keyEquivalent == "," })
        menu.performActionForItem(at: settings)
        var names: [String] = []
        for _ in 0..<100 where names.count < 4 {
            try await Task.sleep(for: .milliseconds(20))
            names = NSApp.windows.filter { $0.toolbar != nil }.flatMap { $0.toolbar?.items ?? [] }.map(\.label).filter { !$0.isEmpty }
        }
        // The window stays open: closing the last one would quit the app, and the tests with it.
        #expect(names == [tr("General"), tr("Appearance"), tr("Editor"), tr("Sync")])
    }
}

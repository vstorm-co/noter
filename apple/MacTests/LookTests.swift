import AppKit
import SwiftUI
import Testing
@testable import Noter

struct LookTests {
    private func kinds(_ line: String, _ language: String) -> [String: CodeColors.Kind] {
        Dictionary(CodeColors.tokens(in: line, language: language).map { ((line as NSString).substring(with: $0.range), $0.kind) }, uniquingKeysWith: { first, _ in first })
    }

    @Test func codeIsColouredByItsLanguage() {
        #expect(kinds("let name: String = \"a // b\" // koniec", "swift") == ["let": .keyword, "String": .name, "\"a // b\"": .string, "// koniec": .comment])
        #expect(kinds("def f(x): return 12  # raz", "py") == ["def": .keyword, "return": .keyword, "12": .number, "# raz": .comment])
        #expect(kinds("{\"klucz\": true, \"b\": \"c\"}", "json") == ["\"klucz\"": .name, "true": .keyword, "\"b\"": .name, "\"c\"": .string])
        #expect(kinds("select 'x' FROM t", "sql") == ["select": .keyword, "'x'": .string, "FROM": .keyword])
        #expect(kinds("let x = 1", "nieznany").isEmpty)
        #expect(CodeColors.name(after: "```Swift title=a") == "swift" && CodeColors.name(after: "~~~ {.python}") == "python" && CodeColors.name(after: "```") == "")
    }

    /// The colours of a whole block follow the word after its fence.
    @Test func changingTheLanguageRecoloursTheBlock() {
        let coordinator = EditorCoordinator()
        let view = coordinator.textView
        view.string = "```\nlet a = 1\nlet b = 2\nlet c = 3\n```\nlet d\n"
        let color = { (at: Int) in view.textStorage?.attribute(.foregroundColor, at: at, effectiveRange: nil) as? NSColor }
        #expect(color(24) != Theme.accent)
        view.insertText("swift", replacementRange: NSRange(location: 3, length: 0))
        let last = (view.string as NSString).range(of: "let c").location
        #expect(color(last) == Theme.accent)
        #expect(color((view.string as NSString).range(of: "let d").location) != Theme.accent)
    }

    @Test func theNoteKeepsItsRoomInANarrowWindow() {
        let wide = PaneWidths.fit(1400, sidebar: 224, list: 260, side: 432)
        #expect(wide == PaneWidths(sidebar: 224, list: 260, side: 432))
        for width in stride(from: 800.0, through: 1400, by: 20) {
            for side in [nil, 432.0] {
                let fit = PaneWidths.fit(width, sidebar: 224, list: 260, side: side)
                #expect(width - (fit.sidebar ?? 0) - (fit.list ?? 0) - (fit.side ?? 0) >= PaneWidths.content, "\(width) \(fit)")
                #expect((fit.side == nil) == (side == nil))
            }
        }
        #expect(PaneWidths.fit(800, sidebar: 224, list: 260, side: nil).list != nil)
    }

    /// With the plain style of the system only the three dots took the click, not the surface around them.
    @Test func aMenuTakesClicksOnItsWholeSurface() async throws {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Menu { Button("a") {} } label: { Image(systemName: "ellipsis").frame(width: 34, height: 34) }
            .menuStyle(.button).buttonStyle(.icon).menuIndicator(.hidden).fixedSize().frame(width: 100, height: 100))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        let opened = Counter()
        let watcher = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            // AppKit posts it on the main thread, where the menu is closed too.
            nonisolated(unsafe) let menu = note.object as? NSMenu
            MainActor.assumeIsolated { opened.count += 1 }
            RunLoop.main.perform(inModes: [.eventTracking]) { MainActor.assumeIsolated { menu?.cancelTracking() } }
        }
        defer { NotificationCenter.default.removeObserver(watcher) }
        for (index, point) in [CGPoint(x: 50, y: 50), CGPoint(x: 50, y: 62), CGPoint(x: 38, y: 50), CGPoint(x: 59, y: 41)].enumerated() {
            let before = opened.count
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: index, clickCount: 1, pressure: 1)
                NSApp.postEvent(try #require(event), atStart: false)
            }
            try await Task.sleep(for: .milliseconds(700))
            // Some versions of macOS report one menu twice.
            #expect(opened.count > before, "\(point)")
        }
    }

    private final class Counter { var count = 0 }
}

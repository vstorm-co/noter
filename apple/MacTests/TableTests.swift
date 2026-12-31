import AppKit
import NoterCore
import Testing
@testable import Noter

struct TableTests {
    private static let table = "| Co | Kto | Ile |\n| --- | :-: | ---: |\n| Strona | **Ola** | 5 |\n| Film | Marek | 120 |"

    private func editor(_ text: String, width: CGFloat = 900) -> (EditorCoordinator, NSWindow) {
        let coordinator = EditorCoordinator()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = coordinator.makeView()
        coordinator.show(text, of: Document(path: "a.md", text: text))
        window.layoutIfNeeded()
        window.makeFirstResponder(coordinator.textView)
        return (coordinator, window)
    }

    private func at(_ word: String, in coordinator: EditorCoordinator) -> Int { (coordinator.textView.string as NSString).range(of: word).location }

    /// Where a word is drawn, from the left edge of the text.
    private func x(_ word: String, in coordinator: EditorCoordinator) -> CGFloat {
        let layout = coordinator.textView.layout!
        layout.ensureLayout(for: coordinator.textView.textContainer!)
        let glyph = layout.glyphIndexForCharacter(at: at(word, in: coordinator))
        return layout.location(forGlyphAt: glyph).x
    }

    private func row(_ word: String, in coordinator: EditorCoordinator) -> TableRow? {
        coordinator.engine.storage.attribute(.table, at: at(word, in: coordinator), effectiveRange: nil) as? TableRow
    }

    @Test func cellsStandInColumns() {
        let (coordinator, window) = editor("wstęp\n\n" + Self.table + "\n\nkoniec\n")
        #expect(x("Co", in: coordinator) == 12)
        #expect(x("Strona", in: coordinator) == 12)
        #expect(x("Film", in: coordinator) == 12)
        // The middle column is centred and the last one ends at the same place.
        #expect(x("Marek", in: coordinator) < x("Kto", in: coordinator))
        #expect(x("120", in: coordinator) < x("5 |", in: coordinator))
        // The signs stay hidden in the row with the caret, so nothing moves while writing.
        coordinator.textView.setSelectedRange(NSRange(location: at("Film", in: coordinator), length: 0))
        #expect(x("Film", in: coordinator) == 12)
        #expect(coordinator.textView.string.contains(Self.table))
        _ = window
    }

    @Test func columnsFollowTheWidestCell() {
        let (coordinator, window) = editor(Self.table)
        let before = x("Kto", in: coordinator)
        coordinator.textView.setSelectedRange(NSRange(location: at("Film", in: coordinator) + 4, length: 0))
        coordinator.textView.insertText(" o naszej aplikacji", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(x("Kto", in: coordinator) > before + 60)
        _ = window
    }

    @Test func onlyRealTablesBecomeTables() {
        for text in ["| sama kreska |\ntekst", "| a | b |\n| c | d |", "```\n| a | b |\n| --- | --- |\n```"] {
            #expect(row("|", in: editor(text).0) == nil, "\(text)")
        }
        let (coordinator, window) = editor(Self.table)
        #expect(row("Film", in: coordinator) != nil)
        // Without the line under the header it is text again, to the last row.
        coordinator.textView.insertText("", replacementRange: NSRange(location: at("| ---", in: coordinator), length: 21))
        #expect(row("Film", in: coordinator) == nil)
        #expect(row("Co", in: coordinator) == nil)
        _ = window
    }

    @Test func wideTablesWrapInsideCells() throws {
        let long = String(repeating: "długi opis tego kroku ", count: 12)
        let (coordinator, window) = editor("| Krok | Opis |\n| --- | --- |\n| Raz | \(long)|\n| Dwa | krótko |\n\nkoniec")
        let wide = try #require(row("Raz", in: coordinator))
        #expect(wide.grid.wraps)
        #expect(wide.grid.width <= coordinator.engine.container.size.width + 1)
        #expect(wide.height > 60)
        let layout = coordinator.textView.layout!
        func height(_ word: String) -> CGFloat { layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: at(word, in: coordinator)), effectiveRange: nil).height }
        coordinator.textView.setSelectedRange(NSRange(location: at("koniec", in: coordinator), length: 0))
        layout.ensureLayout(for: coordinator.engine.container)
        #expect(height("Raz") > 60)
        #expect(height("| ---") == 1)
        // With the caret the row shows its Markdown.
        coordinator.textView.setSelectedRange(NSRange(location: at("Raz", in: coordinator), length: 0))
        layout.ensureLayout(for: coordinator.engine.container)
        #expect(height("Raz") < 40)
        // A click in a drawn row goes to the cell under the mouse.
        coordinator.textView.setSelectedRange(NSRange(location: 0, length: 0))
        layout.ensureLayout(for: coordinator.engine.container)
        let view = coordinator.textView
        let line = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: at("Dwa", in: coordinator)), effectiveRange: nil)
        let place = NSPoint(x: view.textContainerOrigin.x + wide.grid.start(of: 1) + 60, y: view.textContainerOrigin.y + line.midY)
        view.mouseDown(with: try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: view.convert(place, to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        #expect(view.selectedRange().location == at("krótko", in: coordinator) + 6)
    }

    @Test func keysMoveBetweenCellsAndAddRows() {
        let (coordinator, window) = editor("| a | b |\n| --- | --- |\n| c | d |")
        let view = coordinator.textView
        func selected() -> String { (view.string as NSString).substring(with: view.selectedRange()) }
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.insertTab(nil)
        #expect(selected() == "b")
        view.insertTab(nil)
        #expect(selected() == "c")
        view.insertBacktab(nil)
        #expect(selected() == "b")
        view.setSelectedRange(NSRange(location: at("d", in: coordinator), length: 0))
        view.insertTab(nil)
        #expect(view.string == "| a | b |\n| --- | --- |\n| c | d |\n|  |  |")
        view.insertText("e", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(view.string.hasSuffix("\n| e |  |"))
        // Deleting at the start of a cell must not join two cells.
        view.setSelectedRange(NSRange(location: at("d", in: coordinator), length: 0))
        view.deleteBackward(nil)
        #expect(view.string.contains("| c | d |"))
        // Return in an empty last row leaves the table.
        view.setSelectedRange(NSRange(location: at("e", in: coordinator), length: 1))
        view.insertText("", replacementRange: view.selectedRange())
        view.insertNewline(nil)
        #expect(view.string == "| a | b |\n| --- | --- |\n| c | d |\n\n")
        _ = window
    }

    @Test func theCaretGoesPastTheLineUnderTheHeader() {
        let (coordinator, window) = editor("| a | b |\n| --- | --- |\n| c | d |")
        let view = coordinator.textView
        view.setSelectedRange(NSRange(location: at("b", in: coordinator), length: 0))
        view.moveDown(nil)
        #expect(view.selectedRange().location == at("d", in: coordinator))
        view.moveUp(nil)
        #expect(view.selectedRange().location == at("b", in: coordinator))
        _ = window
    }

    @Test func rowsAndColumnsChange() throws {
        let (coordinator, window) = editor("| a | b |\n| --- | --- |\n| c | x\\|y |\n| e |")
        func apply(_ action: TableEdit.Action, at word: String) throws -> String {
            let table = try #require(TableEdit(in: coordinator.engine.storage, at: at(word, in: coordinator)))
            return try #require(table.applying(action)).text
        }
        #expect(try apply(.columnAfter, at: "a") == "| a |  | b |\n| --- | --- | --- |\n| c |  | x\\|y |\n| e |  |  |")
        #expect(try apply(.deleteColumn, at: "a") == "| b |\n| --- |\n| x\\|y |\n|  |")
        #expect(try apply(.deleteRow, at: "c") == "| a | b |\n| --- | --- |\n| e |  |")
        #expect(try apply(.right, at: "b") == "| a | b |\n| --- | ---: |\n| c | x\\|y |\n| e |  |")
        #expect(TableEdit(in: coordinator.engine.storage, at: 2)?.applying(.deleteRow) == nil)
        coordinator.textView.setSelectedRange(NSRange(location: at("c", in: coordinator), length: 0))
        let old = coordinator.textView.string
        coordinator.textView.change(try #require(TableEdit(in: coordinator.engine.storage, at: at("c", in: coordinator))), .rowAbove)
        #expect(coordinator.textView.string != old)
        coordinator.textView.undoManager?.undo()
        #expect(coordinator.textView.string == old)
        _ = window
    }

    @Test func typingInATableStaysFast() {
        let rows = (1...300).map { "| Wiersz \($0) | **tekst** z [[linkiem]] | 📅 2026-12-30 |\n" }.joined()
        let (coordinator, window) = editor("| Nazwa | Opis | Termin |\n| --- | --- | --- |\n" + rows)
        let view = coordinator.textView
        view.setSelectedRange(NSRange(location: at("Wiersz 150", in: coordinator), length: 0))
        let times = (0..<20).map { _ in
            ContinuousClock().measure {
                view.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0))
                window.layoutIfNeeded()
                window.displayIfNeeded()
            }
        }.sorted()
        print("noter-timing: typing in a table of 300 rows median \(times[10]), max \(times[19])")
        #expect(ProcessInfo.processInfo.environment["NOTER_REPORT_TIMING_ONLY"] != nil || times[10] < .milliseconds(12))
    }
}

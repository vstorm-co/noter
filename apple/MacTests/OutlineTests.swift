import AppKit
import NoterCore
import Testing
@testable import Noter

struct OutlineTests {
    private static let text = "# Plan\nwstęp\n\n## Pierwszy **ważny**\n- [ ] raz\n- dwa\n\n### Głębiej\n```\n# kod\n```\n\n## Drugi\nkoniec\n"

    private func editor(_ text: String) -> (EditorCoordinator, NSWindow) {
        let coordinator = EditorCoordinator()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = coordinator.makeView()
        coordinator.show(text, of: Document(path: "a.md", text: text))
        window.layoutIfNeeded()
        window.makeFirstResponder(coordinator.textView)
        return (coordinator, window)
    }

    private func at(_ word: String, in coordinator: EditorCoordinator) -> Int { (coordinator.textView.string as NSString).range(of: word).location }

    /// Where the line with a word is drawn.
    private func line(_ word: String, in coordinator: EditorCoordinator) -> NSRect {
        let layout = coordinator.textView.layout!
        layout.ensureLayout(for: coordinator.textView.textContainer!)
        return layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: at(word, in: coordinator)), effectiveRange: nil)
    }

    private func type(_ text: String, in coordinator: EditorCoordinator) { coordinator.textView.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)) }

    @Test func headingsAreListedWithoutSigns() {
        let (coordinator, window) = editor(Self.text)
        #expect(coordinator.engine.headings().map(\.title) == ["Plan", "Pierwszy ważny", "Głębiej", "Drugi"])
        #expect(coordinator.engine.headings().map(\.level) == [1, 2, 3, 2])
        _ = window
    }

    @Test func foldedSectionTakesNoRoom() {
        let (coordinator, window) = editor(Self.text)
        let (heading, before) = (line("Pierwszy", in: coordinator), line("Drugi", in: coordinator))
        coordinator.engine.fold(at: at("## Pierwszy", in: coordinator))
        let (folded, after) = (line("Pierwszy", in: coordinator), line("Drugi", in: coordinator))
        #expect(folded == heading)
        #expect(after.minY < before.minY - 150)
        // The next heading keeps the space above it and starts a line of its own.
        #expect(after.minY >= folded.maxY && after.minY < folded.maxY + 20)
        #expect(after.height == before.height)
        #expect(coordinator.textView.string == Self.text)
        coordinator.engine.toggleFold(at: at("## Pierwszy", in: coordinator))
        #expect(line("Drugi", in: coordinator) == before)
        _ = window
    }

    @Test func foldedSectionAtTheEndTakesNoRoom() {
        for text in [Self.text, String(Self.text.dropLast())] {
            let (coordinator, window) = editor(text)
            let layout = coordinator.textView.layout!
            let before = layout.usedRect(for: coordinator.textView.textContainer!).height
            coordinator.engine.fold(at: at("## Drugi", in: coordinator))
            _ = line("Drugi", in: coordinator)
            #expect(layout.usedRect(for: coordinator.textView.textContainer!).height < before - 15)
            _ = window
        }
    }

    @Test func headingWithNothingBelowDoesNotFold() {
        let (coordinator, window) = editor("# Pusty\n\n# Ostatni")
        #expect(coordinator.engine.section(at: 0) == nil)
        #expect(coordinator.engine.section(at: at("# Ostatni", in: coordinator)) == nil)
        _ = window
    }

    @Test func caretStaysOutOfHiddenText() {
        let (coordinator, window) = editor(Self.text)
        coordinator.engine.fold(at: at("## Pierwszy", in: coordinator))
        let end = at("\n- [ ] raz", in: coordinator)
        coordinator.textView.setSelectedRange(NSRange(location: at("dwa", in: coordinator), length: 0))
        #expect(coordinator.textView.selectedRange() == NSRange(location: end, length: 0))
        #expect(coordinator.engine.layout.folds.count == 1)
        // A key goes on to the next line.
        #expect(coordinator.engine.outsideFolds(from: NSRange(location: end, length: 0), to: NSRange(location: end + 1, length: 0), byKey: true).location == at("## Drugi", in: coordinator))
        // Something found there has to be seen.
        coordinator.textView.setSelectedRange(NSRange(location: at("dwa", in: coordinator), length: 3))
        #expect(coordinator.engine.layout.folds.isEmpty)
        _ = window
    }

    @Test func writingAroundAFoldMovesIt() {
        let (coordinator, window) = editor(Self.text)
        coordinator.engine.fold(at: at("## Pierwszy", in: coordinator))
        coordinator.textView.setSelectedRange(NSRange(location: at("wstęp", in: coordinator), length: 0))
        type("długi\n", in: coordinator)
        #expect(coordinator.engine.layout.folds.first?.location == at("\n- [ ] raz", in: coordinator))
        // At the end of the heading the letters belong to it.
        coordinator.textView.setSelectedRange(NSRange(location: at("\n- [ ] raz", in: coordinator), length: 0))
        type(" i nowy", in: coordinator)
        #expect(coordinator.textView.string.contains("**ważny** i nowy\n- [ ] raz"))
        #expect(coordinator.engine.layout.folds.first?.location == at("\n- [ ] raz", in: coordinator))
        coordinator.textView.setSelectedRange(NSRange(location: (coordinator.textView.string as NSString).length, length: 0))
        type("po", in: coordinator)
        #expect(coordinator.engine.layout.folds.count == 1)
        _ = window
    }

    @Test func hiddenTextIsNotChangedUnseen() {
        for (place, delete) in [("## Drugi", #selector(NSTextView.deleteBackward)), ("\n- [ ] raz", #selector(NSTextView.deleteForward))] {
            let (coordinator, window) = editor(Self.text)
            coordinator.engine.fold(at: at("## Pierwszy", in: coordinator))
            coordinator.textView.setSelectedRange(NSRange(location: at(place, in: coordinator), length: 0))
            coordinator.textView.doCommand(by: delete)
            #expect(coordinator.textView.string == Self.text)
            #expect(coordinator.engine.layout.folds.isEmpty)
            _ = window
        }
    }

    @Test func returnAndALostHeadingOpenTheSection() {
        let (coordinator, window) = editor(Self.text)
        coordinator.engine.fold(at: at("## Pierwszy", in: coordinator))
        coordinator.textView.setSelectedRange(NSRange(location: at("\n- [ ] raz", in: coordinator), length: 0))
        coordinator.textView.insertNewline(nil)
        #expect(coordinator.engine.layout.folds.isEmpty)
        #expect(coordinator.textView.string.contains("**ważny**\n\n- [ ] raz"))
        coordinator.engine.fold(at: at("## Pierwszy", in: coordinator))
        #expect(coordinator.engine.layout.folds.count == 1)
        coordinator.textView.insertText("", replacementRange: NSRange(location: at("## Pierwszy", in: coordinator), length: 3))
        #expect(coordinator.engine.layout.folds.isEmpty)
        _ = window
    }

    @Test func wholeFoldedSectionCanBeDeletedAndComesBack() {
        let (coordinator, window) = editor(Self.text)
        coordinator.engine.fold(at: at("## Pierwszy", in: coordinator))
        let start = at("## Pierwszy", in: coordinator)
        coordinator.textView.insertText("", replacementRange: NSRange(location: start, length: at("## Drugi", in: coordinator) - start))
        #expect(coordinator.textView.string == "# Plan\nwstęp\n\n## Drugi\nkoniec\n")
        #expect(coordinator.engine.layout.folds.isEmpty)
        coordinator.textView.undoManager?.undo()
        #expect(coordinator.textView.string == Self.text)
        _ = window
    }

    @Test func foldsStayWhenAnotherProgramChangesTheNote() {
        let text = Self.text
        let (coordinator, window) = editor(text)
        let document = Document(path: "a.md", text: text)
        coordinator.show(text, of: document)
        coordinator.engine.fold(at: at("## Pierwszy", in: coordinator))
        coordinator.show(text.replacing("koniec", with: "koniec zmieniony"), of: document)
        #expect(coordinator.engine.layout.folds.first?.location == at("\n- [ ] raz", in: coordinator))
        // Another note starts with everything open.
        coordinator.show(text, of: Document(path: "b.md", text: text))
        #expect(coordinator.engine.layout.folds.isEmpty)
        _ = window
    }

    @Test func foldingAllFoldsTheSectionsOfTheNote() {
        let (coordinator, window) = editor(Self.text)
        coordinator.engine.foldAll()
        #expect(coordinator.engine.foldedLines == ["## Pierwszy **ważny**\n", "## Drugi\n"])
        coordinator.engine.unfoldAll()
        #expect(coordinator.engine.layout.folds.isEmpty)
        _ = window
    }
}

import AppKit
import NoterCore
import SwiftUI
import Testing
@testable import Noter

struct EditorTests {
    private func editor(_ text: String) -> (EditorCoordinator, NSWindow) {
        let coordinator = EditorCoordinator()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = coordinator.makeView()
        coordinator.show(text, of: Document(path: "a.md", text: text))
        window.layoutIfNeeded()
        return (coordinator, window)
    }

    private func visible(_ coordinator: EditorCoordinator) -> String {
        let layout = coordinator.textView.layout!
        layout.ensureLayout(for: coordinator.textView.textContainer!)
        let text = coordinator.textView.string as NSString
        return (0..<layout.numberOfGlyphs).filter { !layout.propertyForGlyph(at: $0).contains(.null) && !layout.propertyForGlyph(at: $0).contains(.controlCharacter) }
            .map { text.substring(with: NSRange(location: layout.characterIndexForGlyph(at: $0), length: 1)) }.joined()
    }

    @Test func markersHideOutsideTheParagraphWithTheCaret() {
        let (coordinator, window) = editor("# Tytuł\n**gruby** i [[Plan|link]]\n- [ ] zadanie\n")
        #expect(visible(coordinator).hasPrefix("Tytuł"))
        #expect(visible(coordinator).contains("gruby i link"))
        window.makeFirstResponder(coordinator.textView)
        coordinator.textView.setSelectedRange(NSRange(location: 12, length: 0))
        #expect(visible(coordinator).contains("**gruby** i [[Plan|link]]"))
        #expect(!visible(coordinator).contains("# Tytuł"))
        #expect(!visible(coordinator).contains("[ ]"))
    }

    @Test func stylingNeverChangesTheText() {
        let text = "---\n> [!note] Uwaga\n```\n# kod\n```\n1. raz ==dwa== ~~trzy~~ `x`\n* [x] ok 📅 2026-12-30\n"
        let (coordinator, _) = editor(text)
        #expect(coordinator.textView.string == text)
    }

    @Test func openingAndClosingAFenceRestylesWhatFollows() {
        let (coordinator, _) = editor("raz\n**dwa**\n")
        let view = coordinator.textView
        view.insertText("```\n", replacementRange: NSRange(location: 0, length: 0))
        #expect(view.textStorage?.attribute(.fence, at: 10, effectiveRange: nil) as? String == "")
        view.insertText("", replacementRange: NSRange(location: 0, length: 4))
        #expect(view.textStorage?.attribute(.fence, at: 5, effectiveRange: nil) == nil)
    }

    @Test func returnContinuesAndEndsLists() {
        let (coordinator, _) = editor("- [x] raz")
        let view = coordinator.textView
        view.setSelectedRange(NSRange(location: 9, length: 0))
        view.insertNewline(nil)
        #expect(view.string == "- [x] raz\n- [ ] ")
        view.insertNewline(nil)
        #expect(view.string == "- [x] raz\n")
        #expect(ListItem("9. dziewięć")?.next(lead: "") == "10. ")
    }

    /// Types like a person: every character on its own.
    private func type(_ keys: String, in view: MarkdownTextView) {
        for key in keys {
            key == "\n" ? view.insertNewline(nil) : view.insertText(String(key), replacementRange: NSRange(location: NSNotFound, length: 0))
        }
    }

    @Test func slashInsertsComponents() {
        for (keys, expected) in [
            ("/task\nmleko\nchleb", "- [ ] mleko\n- [ ] chleb"),
            ("/task mleko", "- [ ] mleko"),
            ("/zad\nmleko", "- [ ] mleko"),
            ("/numer\nraz\ndwa\n\nkoniec", "1. raz\n2. dwa\nkoniec"),
            ("/nagłówek 2\nTytuł", "## Tytuł"),
            ("tekst /h1\n", "# tekst "),
            ("- punkt /task\n", "- [ ] punkt "),
            ("/kod\nx = 1", "```\nx = 1\n```"),
            ("/linia\ndalej", "***\ndalej"),
            ("a/task", "a/task"),
            ("/usr ", "/usr "),
        ] {
            let (coordinator, _) = editor("")
            type(keys, in: coordinator.textView)
            #expect(coordinator.textView.string == expected, "\(keys)")
            #expect(coordinator.textView.slash.start == nil, "\(keys)")
        }
    }

    @Test func aWordAfterAtBecomesADate() {
        let (today, tomorrow) = (Day.iso(), Day.iso(adding: 1))
        for (keys, expected) in [
            ("- [ ] Oferta @jutro dla Oli", "- [ ] Oferta 📅 \(tomorrow) dla Oli"), ("Od @today, do @tomorrow.", "Od \(today), do \(tomorrow)."),
            ("- [ ] raz @dziś\ndwa", "- [ ] raz 📅 \(today)\n- [ ] dwa"), ("1. @jutro\ndwa", "1. \(tomorrow)\n2. dwa"),
            ("ola@today ", "ola@today "), ("@ola ", "@ola "), ("```\n@today ", "```\n@today "),
        ] {
            let (coordinator, _) = editor("")
            type(keys, in: coordinator.textView)
            #expect(coordinator.textView.string == expected, "\(keys)")
            #expect(coordinator.textView.selectedRange().location == expected.utf16.count, "\(keys)")
        }
        let (coordinator, _) = editor("")
        let view = coordinator.textView
        type("raz @jutro ", in: view)
        view.undoManager?.undo()
        #expect(view.string == "raz @jutro ")
        type("dwa ", in: view)
        #expect(view.string == "raz @jutro dwa ")
    }

    @Test func slashMenuFollowsTheKeyboard() {
        let (coordinator, _) = editor("")
        let view = coordinator.textView
        type("/", in: view)
        view.moveDown(nil)
        #expect(view.slash.items[view.slash.selected].id == "list")
        view.cancelOperation(nil)
        #expect(view.slash.start == nil)
        #expect(view.string == "/")
        type("\n", in: view)
        #expect(view.string == "/\n")
    }

    @Test func numbersStayInOrder() {
        let (coordinator, _) = editor("1. a\n2. b\n3. c\n")
        let view = coordinator.textView
        view.setSelectedRange(NSRange(location: 4, length: 0))
        type("\nx", in: view)
        #expect(view.string == "1. a\n2. x\n3. b\n4. c\n")
        view.insertTab(nil)
        #expect(view.string == "1. a\n   1. x\n2. b\n3. c\n")
        #expect(view.selectedRange().location == 12)
        view.insertBacktab(nil)
        #expect(view.string == "1. a\n2. x\n3. b\n4. c\n")
        view.setSelectedRange(NSRange(location: 8, length: 0))
        view.deleteBackward(nil)
        #expect(view.string == "1. a\nx\n3. b\n4. c\n")
    }

    @Test func renumberingLooksTheSameAsOpeningTheNote() {
        let (coordinator, _) = editor((8...12).map { "\($0). **b**\n" }.joined())
        let view = coordinator.textView
        view.setSelectedRange(NSRange(location: 8, length: 0))
        type("\nx", in: view)
        #expect(view.string == "8. **b**\n9. x\n10. **b**\n11. **b**\n12. **b**\n13. **b**\n")
        #expect(view.selectedRange().location == 13)
        let (fresh, _) = editor(view.string)
        for i in 0..<fresh.textView.textStorage!.length {
            let (ours, theirs) = (view.textStorage!.attributes(at: i, effectiveRange: nil), fresh.textView.textStorage!.attributes(at: i, effectiveRange: nil))
            #expect(NSDictionary(dictionary: ours) == NSDictionary(dictionary: theirs), "character \(i)")
        }
        view.undoManager?.undo()
        #expect(view.string == (8...12).map { "\($0). **b**\n" }.joined())
    }

    @Test func formattingIsSwitchedOnAndOff() {
        let (coordinator, _) = editor("ala ma kota")
        let view = coordinator.textView
        for (mark, expected) in [("**", "ala **ma** kota"), ("*", "ala ***ma*** kota"), ("*", "ala **ma** kota"), ("**", "ala ma kota")] {
            if view.selectedRange().location == 11 || view.selectedRange().location == 0 { view.setSelectedRange(NSRange(location: 5, length: 0)) }
            view.wrapSelection(in: mark)
            #expect(view.string == expected)
        }
        view.setSelectedRange(NSRange(location: 11, length: 0))
        view.insertText(" ", replacementRange: view.selectedRange())
        view.wrapSelection(in: "**")
        view.wrapSelection(in: "**")
        #expect(view.string == "ala ma kota ")
    }

    @Test func changesOnDiskAreNoticed() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var noticed = 0
        let watcher = FolderWatcher(folder: folder.path) { noticed += 1 }
        try await Task.sleep(for: .milliseconds(200))
        try "tekst".write(to: folder.appending(path: "a.md"), atomically: true, encoding: .utf8)
        for _ in 0..<40 where noticed == 0 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(noticed > 0)
        withExtendedLifetime(watcher) {}
    }

    @Test func listsAreNotContinuedInCode() {
        let (coordinator, _) = editor("```\n  - a\n```\n")
        coordinator.textView.setSelectedRange(NSRange(location: 9, length: 0))
        type("\n", in: coordinator.textView)
        #expect(coordinator.textView.string == "```\n  - a\n  \n```\n")
    }

    @Test func firstLetterDoesNotMoveTheLine() throws {
        let (coordinator, _) = editor("raz\n\nkoniec\n")
        let view = coordinator.textView
        view.setSelectedRange(NSRange(location: 3, length: 0))
        let layout = try #require(view.layout)
        let line = { () -> NSRect in
            layout.ensureLayout(for: view.textContainer!)
            return layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: 4), effectiveRange: nil)
        }
        type("\n", in: view)
        let empty = line()
        type("a", in: view)
        #expect(line() == empty)
        #expect(empty.height == 26)
    }

    @Test func checkboxTogglesWithoutMovingTheCaret() {
        let (coordinator, _) = editor("tekst\n  - [ ] raz\n")
        let view = coordinator.textView
        view.setSelectedRange(NSRange(location: 3, length: 0))
        view.toggleCheckbox(inLineAt: 10)
        #expect(view.string == "tekst\n  - [x] raz\n")
        #expect(view.selectedRange().location == 3)
        view.toggleCheckbox(inLineAt: 0)
        #expect(view.string == "- [ ] tekst\n  - [x] raz\n")
        #expect(view.selectedRange().location == 9)
    }

    @Test func backlinksStartBelowTheText() throws {
        let (coordinator, window) = editor(String(repeating: "wiersz\n", count: 60))
        window.layoutIfNeeded()
        let layout = try #require(coordinator.textView.layout)
        let used = layout.usedRect(for: coordinator.textView.textContainer!).height
        #expect(coordinator.textView.frame.height >= used)
        #expect(coordinator.column.frame.height > used)
    }

    @Test func emojiKeepsAFontThatHasIt() {
        let (coordinator, _) = editor("- [ ] raz 📅 2026-12-30\n")
        let font = coordinator.textView.textStorage?.attribute(.font, at: 10, effectiveRange: nil) as? NSFont
        #expect(font?.fontName.contains("Emoji") == true)
    }

    @Test func hiddenMarkersKeepTheSpacingOfTheirLine() throws {
        let (coordinator, _) = editor("tekst\n\n> cytat\n\nkoniec\n")
        let layout = try #require(coordinator.textView.layout)
        layout.ensureLayout(for: coordinator.textView.textContainer!)
        let line = { layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: $0), effectiveRange: nil) }
        #expect(line(7) == line(10))
        #expect(line(10).height == 50)
    }

    @Test func datesReadAsWords() throws {
        let now = try #require(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 22)))
        let label = { MarkdownStyle.dateLabel(year: $0, month: $1, day: $2, time: $3, now: now, language: .pl) }
        #expect(label("2026", "12", "29", "15:00") == "dziś 15:00")
        #expect(label("2026", "12", "30", nil) == "jutro")
        #expect(label("2027", "01", "01", nil) == "piątek")
        #expect(label("2026", "13", "40", nil) == nil)
        #expect(MarkdownStyle.dateLabel(year: "2026", month: "12", day: "29", time: "15:00", now: now, language: .en) == "today 15:00")
        #expect(MarkdownStyle.dateLabel(year: "2027", month: "01", day: "01", time: nil, now: now, language: .en) == "Friday")
    }

    @Test func linesHaveTheHeightFromTheDesign() throws {
        let (coordinator, _) = editor("raz dwa\ntrzy\n\n- [ ] zadanie\n- [ ] drugie\n- [ ] trzecie\n")
        let layout = try #require(coordinator.textView.layout)
        layout.ensureLayout(for: coordinator.textView.textContainer!)
        let height = { layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: $0), effectiveRange: nil).height }
        #expect(height(1) == 26)
        #expect(height(13) == 14)
        #expect(height(35) == 32)
    }

    @Test func conflictChoicesBuildTheText() {
        let chunks: [MergeChunk] = [.agreed(text: "a"), .conflict(base: "b", ours: "o", theirs: "t"), .agreed(text: "")]
        #expect(SaveConflict.text(chunks, [1: .ours]) == "a\no\n")
        #expect(SaveConflict.text(chunks, [1: .both]) == "a\no\nt\n")
    }

    /// The thresholds from the plan, on a note of 10,000 lines, through the same views as in the app.
    @Test func longNoteStaysFast() throws {
        let block = "## Nagłówek\nZwykły **tekst** z [[linkiem]] i #tagiem oraz `kodem`.\n- [ ] zadanie 📅 2026-12-30\n- punkt\n\n"
        let numbered = { (count: Int) in (1...count).map { "\($0). punkt\n" }.joined() }
        let text = "wstęp\n\n" + numbered(100) + "\nśrodek\n\n" + numbered(300) + "\n" + String(repeating: block, count: 2000)
        let clock = ContinuousClock()
        // Shared CI machines are too uneven for limits; they only print the times.
        let enforced = ProcessInfo.processInfo.environment["NOTER_REPORT_TIMING_ONLY"] == nil
        func open() -> (Duration, NSWindow, Document, EditorProxy) {
            let (document, proxy) = (Document(path: "a.md", text: text), EditorProxy())
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let time = clock.measure {
                window.contentView = NSHostingView(rootView: EditorView(
                    document: document, proxy: proxy, onChange: { document.body = $0 }, onOpen: { _ in }, onAttach: { _, _ in }, onFiles: { _ in }, onRecord: {},
                    picture: { _, _ in nil }, completions: { _ in [] }, header: { Text(document.title) }, footer: { Text("koniec") }))
                window.layoutIfNeeded()
            }
            return (time, window, document, proxy)
        }
        let first = open().0
        let (second, window, document, proxy) = open()
        let opening = min(first, second)
        let view = try #require(proxy.textView)
        window.makeFirstResponder(view)
        func measure(_ name: String, count: Int, limit: Duration = .milliseconds(8), _ step: () -> Void, then prepare: () -> Void = {}) {
            func settle() {
                RunLoop.main.run(mode: .default, before: .distantPast)
                window.layoutIfNeeded()
                view.layoutManager!.ensureLayout(forBoundingRect: view.visibleRect, in: view.textContainer!)
                window.displayIfNeeded()
            }
            settle()
            // The better of two rounds: other programs can slow one of them down.
            let rounds = (0..<2).map { _ in
                (0..<count).map { _ in
                    let time = clock.measure { step(); settle() }
                    prepare()
                    settle()
                    return time
                }.sorted()
            }
            let times = rounds.min { $0[count * 95 / 100] < $1[count * 95 / 100] }!
            let slow = times[count * 95 / 100]
            print("noter-timing: \(name) median \(times[count / 2]), p95 \(slow), max \(times[count - 1])")
            #expect(!enforced || slow < limit, "\(name)")
        }
        print("noter-timing: open \(opening)")
        #expect(!enforced || opening < .milliseconds(300))
        let none = NSRange(location: NSNotFound, length: 0)
        view.setSelectedRange(NSRange(location: 5, length: 0))
        measure("letter", count: 200) { view.insertText("a", replacementRange: none) }
        measure("return", count: 40) { view.insertNewline(nil) }
        measure("slash", count: 40) { view.insertText("/", replacementRange: none) } then: { view.deleteBackward(nil) }
        // Return at the top of a list renumbers everything below it, which may take one frame at 60 Hz.
        for (items, options) in [(100, NSString.CompareOptions()), (300, .backwards)] {
            let start = (view.string as NSString).range(of: "\n1. punkt", options: options).location + 9
            view.setSelectedRange(NSRange(location: start, length: 0))
            measure("list of \(items)", count: 40, limit: .milliseconds(16)) { view.insertNewline(nil) } then: { view.insertText("b", replacementRange: none) }
        }
        measure("caret", count: 200) { view.moveDown(nil) }
        #expect(document.body == view.string)
    }

    @Test func onlyWhatOthersWroteIsFresh() {
        func fresh(_ old: String, _ new: String) -> [String] { MarkdownEngine.freshLines(in: new, since: old).map { (new as NSString).substring(with: $0) } }
        #expect(fresh("a\nb\nc\n", "a\nb\nc\n") == [])
        #expect(fresh("a\nb\nc\n", "a\nnew\nb\nc\nend 🎉\n") == ["new", "end 🎉"])
        #expect(fresh("a\n", "a\n\none\ntwo\n") == ["one\ntwo"])
        #expect(fresh("a\nb\n", "a\n") == [])
        #expect(MarkdownEngine.freshLines(in: "a\nb", since: "a", limit: 1) == [])
    }

    @Test func anEditorTintsAnOutsideChangeUntilTheNextKey() {
        let (editor, document) = (EditorCoordinator(), Document(path: "a.md", text: "one\n"))
        editor.show("one\n", of: document)
        #expect(editor.engine.layout.fresh.lines.isEmpty)
        editor.show("one\ntwo\n", of: document)
        #expect(editor.engine.layout.fresh.lines == [NSRange(location: 4, length: 3)])
        editor.textView.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        #expect(editor.engine.layout.fresh.lines.isEmpty)
    }
}

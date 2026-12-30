import AppKit
import Testing
@testable import Noter

struct ListTests {
    private func editor(_ text: String, caret: Int) -> (MarkdownTextView, EditorCoordinator) {
        let coordinator = EditorCoordinator()
        coordinator.show(text, of: Document(path: "a.md", text: text))
        coordinator.textView.setSelectedRange(NSRange(location: caret, length: 0))
        return (coordinator.textView, coordinator)
    }

    /// The new line and the new numbers are one change, so the result is checked against a note opened with the same text.
    @Test func returnInANumberedListGivesOneConsistentResult() throws {
        let long = (1...120).map { "\($0). **b** punkt\n" }.joined()
        let longer = "1. **b** punkt\n2. \n" + (2...120).map { "\($0 + 1). **b** punkt\n" }.joined()
        for (text, caret, expected, end) in [
            (long, 14, longer, 18),
            ("1. raz dwa\n2. trzy\n", 6, "1. raz\n2.  dwa\n3. trzy\n", 10),
            ("1. raz", 6, "1. raz\n2. ", 10),
            ("1. raz\n7. dwa\n8. trzy", 13, "1. raz\n2. dwa\n3. \n4. trzy", 17),
            ("9) raz\n10) dwa\n", 6, "9) raz\n10) \n11) dwa\n", 11),
            ("1. a\n   1. b\n   2. c\n2. d\n", 12, "1. a\n   1. b\n   2. \n   3. c\n2. d\n", 19),
            ("8. a\n9. b\n12. c\n", 9, "8. a\n9. b\n10. \n11. c\n", 14),
        ] {
            let (view, coordinator) = editor(text, caret: caret)
            var reported = ""
            coordinator.onChange = { reported = $0 }
            view.insertNewline(nil)
            #expect(view.string == expected)
            #expect(reported == expected)
            #expect(view.selectedRange() == NSRange(location: end, length: 0), "\(expected)")
            let fresh = try #require(editor(expected, caret: 0).0.textStorage), ours = try #require(view.textStorage)
            for i in 0..<fresh.length {
                #expect(NSDictionary(dictionary: ours.attributes(at: i, effectiveRange: nil)) == NSDictionary(dictionary: fresh.attributes(at: i, effectiveRange: nil)), "\(expected) \(i)")
            }
        }
    }

    @Test func undoTakesBackTheLineAndTheNumbers() {
        let text = "1. raz\n2. dwa\n3. trzy\n"
        let (view, coordinator) = editor(text, caret: 6)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = coordinator.makeView()
        view.insertNewline(nil)
        #expect(view.string == "1. raz\n2. \n3. dwa\n4. trzy\n")
        view.undoManager?.undo()
        #expect(view.string == text)
        #expect(view.selectedRanges == [NSValue(range: NSRange(location: 6, length: 0))])
        view.undoManager?.redo()
        #expect(view.string == "1. raz\n2. \n3. dwa\n4. trzy\n")
        #expect(view.selectedRanges == [NSValue(range: NSRange(location: 10, length: 0))])
    }

    @Test func slashAfterTheEndOfAListStaysOnItsLine() {
        let (view, _) = editor("- [ ] raz", caret: 9)
        view.insertNewline(nil)
        view.insertText("dwa", replacementRange: NSRange(location: NSNotFound, length: 0))
        view.insertNewline(nil)
        view.insertNewline(nil)
        let ended = view.string
        view.insertText("/", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(view.string == ended + "/")
        view.cancelOperation(nil)
        view.deleteBackward(nil)
        #expect(view.string == ended && ended.hasPrefix("- [ ] raz\n- [ ] dwa\n"))
    }

    @Test func aRepeatRuleIsShownAsALabel() throws {
        let text = "- [ ] Przegląd 🔁 every monday, friday 📅 2026-12-30\n"
        let (view, _) = editor(text, caret: (text as NSString).length)
        let at = (text as NSString).range(of: "🔁").location
        #expect(view.textStorage?.attribute(.date, at: at, effectiveRange: nil) as? FieldLabel == FieldLabel(symbol: "repeat", text: "every monday, friday"))
        for label in [FieldLabel(symbol: "repeat", text: "every monday, friday"), FieldLabel(symbol: "calendar", text: "15 Jan 2020")] {
            let line = label.symbol == "repeat" ? "raz 🔁 every monday, friday 📅 2026-12-30\nkoniec" : "raz 📅 2020-01-15 dwa\nkoniec"
            let (view, _) = editor(line, caret: (line as NSString).length)
            let layout = try #require(view.layoutManager)
            let x = { (character: Int) in layout.location(forGlyphAt: layout.glyphIndexForCharacter(at: character)).x }
            var shown = NSRange()
            _ = view.textStorage?.attribute(.date, at: 4, longestEffectiveRange: &shown, in: NSRange(location: 0, length: (line as NSString).length))
            #expect(abs(x(NSMaxRange(shown)) - x(4) - MarkdownLayoutManager.dateWidth(label)) < 1, "\(label.text)")
        }
    }

    @Test func fieldsForProgramsAreHiddenAndTheOthersAreLabels() throws {
        let text = "- [x] Raz ⌛ 45m ➕ 2020-01-01 🆔 ab12 ✅ 2020-01-15\n- 🆔 punkt\n"
        let (view, _) = editor(text, caret: (text as NSString).length)
        let storage = try #require(view.textStorage)
        let at = { (part: String) in (text as NSString).range(of: part).location }
        #expect(storage.attribute(.date, at: at("⌛"), effectiveRange: nil) as? FieldLabel == FieldLabel(symbol: "hourglass", text: "45m", quiet: true))
        #expect((storage.attribute(.date, at: at("✅"), effectiveRange: nil) as? FieldLabel)?.symbol == "checkmark")
        for hidden in ["➕", "ab12"] { #expect(storage.attribute(.marker, at: at(hidden), effectiveRange: nil) != nil) }
        #expect(storage.attribute(.marker, at: at("🆔 punkt"), effectiveRange: nil) == nil)
    }

    @Test func priorityAndTimeAreLabelsInEitherOrder() throws {
        let text = "- [ ] Raz ⏫ 🕒 9:30\n- [ ] Dwa 🔽 🕒 15:00 📅 2020-01-15\n- [ ] Trzy 📅 2020-01-15 🕒 16:00\n"
        let (view, _) = editor(text, caret: (text as NSString).length)
        let storage = try #require(view.textStorage)
        func label(_ mark: String, _ line: Int) -> FieldLabel? {
            let start = (text as NSString).range(of: "- [ ] " + ["Raz", "Dwa", "Trzy"][line]).location
            let at = (text as NSString).range(of: mark, range: NSRange(location: start, length: text.utf16.count - start)).location
            return storage.attribute(.date, at: at, effectiveRange: nil) as? FieldLabel
        }
        #expect(label("⏫", 0)?.symbol == "flag.fill" && label("⏫", 0)?.quiet == false)
        #expect(label("🕒", 0) == FieldLabel(symbol: "clock", text: "9:30"))
        #expect(label("🔽", 1)?.quiet == true)
        #expect(label("🕒", 1)?.text == "15 Jan 2020 15:00" && label("🕒", 1) == label("📅", 1))
        #expect(label("📅", 2)?.text == "15 Jan 2020 16:00" && label("🕒", 2) == label("📅", 2))
    }
}

import NoterCore
import SwiftUI
import Testing
import UIKit
@testable import NoterPhone

@MainActor struct EditorTests {
    private func editor(_ text: String) throws -> (view: NoteTextView, coordinator: NoteEditorCoordinator, window: UIWindow) {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let (coordinator, window) = (NoteEditorCoordinator(), UIWindow(windowScene: scene))
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        let controller = UIViewController()
        controller.view.addSubview(coordinator.textView)
        window.rootViewController = controller
        window.isHidden = false
        coordinator.textView.frame = window.bounds
        coordinator.set(scale: 17 / 16)
        coordinator.show(text, of: Document(path: "a.md", text: text))
        coordinator.textView.layoutIfNeeded()
        return (coordinator.textView, coordinator, window)
    }

    private func visible(_ coordinator: NoteEditorCoordinator) -> String {
        let (layout, text) = (coordinator.engine.layout, coordinator.engine.storage.string as NSString)
        layout.ensureLayout(for: coordinator.engine.container)
        return (0..<layout.numberOfGlyphs).filter { layout.propertyForGlyph(at: $0).isDisjoint(with: [.null, .controlCharacter]) }
            .map { text.substring(with: NSRange(location: layout.characterIndexForGlyph(at: $0), length: 1)) }.joined()
    }

    /// Types like the keyboard: the delegate is asked first.
    private func type(_ keys: String, in view: NoteTextView) {
        for key in keys {
            if view.delegate?.textView?(view, shouldChangeTextIn: view.selectedRange, replacementText: String(key)) != false { view.insertText(String(key)) }
        }
    }

    private func delete(in view: NoteTextView) {
        let range = NSRange(location: view.selectedRange.location - 1, length: 1)
        if view.delegate?.textView?(view, shouldChangeTextIn: range, replacementText: "") != false { view.deleteBackward() }
    }

    @Test func markersHideOutsideTheParagraphWithTheCaret() throws {
        let (view, coordinator, window) = try editor("# Tytuł\n**gruby** i [[Plan|link]]\n- [ ] zadanie\n")
        defer { window.isHidden = true }
        #expect(visible(coordinator).hasPrefix("Tytuł") && visible(coordinator).contains("gruby i link"))
        #expect(view.becomeFirstResponder())
        view.selectedRange = NSRange(location: 12, length: 0)
        #expect(visible(coordinator).contains("**gruby** i [[Plan|link]]"))
        #expect(!visible(coordinator).contains("# Tytuł") && !visible(coordinator).contains("[ ]"))
        #expect(view.text == "# Tytuł\n**gruby** i [[Plan|link]]\n- [ ] zadanie\n")
    }

    @Test func aTapChangesACheckboxOrOpensALink() throws {
        let (view, coordinator, window) = try editor("- [ ] mleko\n\nzobacz [[Plan]]\n")
        defer { window.isHidden = true }
        let layout = coordinator.engine.layout, inset = view.textContainerInset
        let box = layout.widgetRect(at: 0).offsetBy(dx: inset.left, dy: inset.top)
        #expect(view.hit(at: CGPoint(x: box.midX, y: box.midY)) == .checkbox(0))
        #expect(view.hit(at: CGPoint(x: box.midX - 14, y: box.midY)) == .checkbox(0))
        #expect(view.hit(at: CGPoint(x: box.maxX + 60, y: box.midY)) == nil)
        view.toggleCheckbox(at: 0)
        #expect(view.text.hasPrefix("- [x] mleko"))
        view.toggleCheckbox(at: 0)
        #expect(view.text.hasPrefix("- [ ] mleko"))
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: 23, length: 2), actualCharacterRange: nil)
        let link = layout.boundingRect(forGlyphRange: glyphs, in: coordinator.engine.container).offsetBy(dx: inset.left, dy: inset.top)
        guard case .link(let target) = view.hit(at: CGPoint(x: link.midX, y: link.midY)) else { Issue.record("no link under the finger"); return }
        #expect(target.name == "Plan" && target.wiki)
    }

    @Test func aPictureTakesNoMoreRoomThanItIsDrawnIn() throws {
        let (view, coordinator, window) = try editor("")
        defer { window.isHidden = true }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 580, height: 400)).image { $0.fill(CGRect(x: 0, y: 0, width: 580, height: 400)) }
        coordinator.engine.picture = { _, _ in image }
        coordinator.show("![[a.png]]\ndalej\n", of: Document(path: "b.md", text: ""))
        for width in [390.0, 600] {
            view.frame.size.width = width
            view.layoutIfNeeded()
            let layout = coordinator.engine.layout
            let next = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: 12), effectiveRange: nil).minY
            let shown = MarkdownStyle.pictureSize(image, width: width - 40).height
            #expect(next > shown && next < shown + 60)
        }
    }

    @Test func picturesGetLinesOfTheirOwn() throws {
        for (start, caret, expected) in [("", 0, "![[a.png]]\n"), ("tekst", 5, "tekst\n![[a.png]]\n"), ("jeden\ndwa", 6, "jeden\n![[a.png]]\ndwa")] {
            let (view, _, window) = try editor(start)
            defer { window.isHidden = true }
            view.selectedRange = NSRange(location: caret, length: 0)
            view.insert(lines: "![[a.png]]")
            #expect(view.text == expected)
        }
    }

    @Test func aCopiedPictureIsAttachedAndCopiedTextIsNot() throws {
        let (view, _, window) = try editor("")
        defer { (window.isHidden, UIPasteboard.general.items) = (true, []) }
        var attached: [NewPicture] = []
        view.onAttach = { attached += $0 }
        let png = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { $0.fill(CGRect(x: 0, y: 0, width: 4, height: 4)) }
        UIPasteboard.general.setData(png, forPasteboardType: "public.png")
        #expect(view.canPerformAction(#selector(NoteTextView.paste(_:)), withSender: nil))
        view.paste(nil)
        #expect(attached.map(\.data) == [png] && attached.first?.name.hasSuffix(".png") == true && view.text.isEmpty)
        UIPasteboard.general.items = [["public.png": png, "public.utf8-plain-text": "tekst"]]
        view.paste(nil)
        #expect(attached.count == 1)
    }

    @Test func slashInsertsComponents() throws {
        for (start, keys, expected) in [
            ("", "/h1 Plan", "# Plan"), ("mleko ", "/task ", "- [ ] mleko "), ("## Plan ", "/lista ", "- Plan "), ("", "/cod\n", "```\n\n```"),
            ("", "a/h1 b", "a/h1 b"), ("```\n", "/h1 b", "```\n/h1 b"), ("", "/zzz ", "/zzz "), ("1. a\n2. b\nc", " /number ", "1. a\n2. b\n3. c "),
        ] {
            let (view, coordinator, window) = try editor(start)
            defer { withExtendedLifetime(coordinator) { window.isHidden = true } }
            view.selectedRange = NSRange(location: start.utf16.count, length: 0)
            type(keys, in: view)
            #expect(view.text == expected, "\(keys)")
            #expect(view.slash.start == nil, "\(keys)")
        }
    }

    @Test func aWordAfterAtBecomesADate() throws {
        let tomorrow = Day.iso(adding: 1)
        for (keys, expected) in [
            ("- [ ] Oferta @jutro dla Oli", "- [ ] Oferta 📅 \(tomorrow) dla Oli"), ("Do @tomorrow. Tak", "Do \(tomorrow). Tak"),
            ("- [ ] raz @jutro\ndwa", "- [ ] raz 📅 \(tomorrow)\n- [ ] dwa"), ("@jutro\ndwa", "\(tomorrow)\ndwa"), ("ola@today ", "ola@today "), ("```\n@today ", "```\n@today "),
        ] {
            let (view, coordinator, window) = try editor("")
            defer { withExtendedLifetime(coordinator) { window.isHidden = true } }
            type(keys, in: view)
            #expect(view.text == expected, "\(keys)")
            #expect(view.selectedRange.location == expected.utf16.count, "\(keys)")
        }
    }

    @Test func slashAsksForWhatCannotBeTyped() throws {
        let (view, coordinator, window) = try editor("")
        defer { withExtendedLifetime(coordinator) { window.isHidden = true } }
        var asked: [String] = []
        (view.onLink, view.onRecord, view.onPicture) = ({ asked.append("link") }, { asked.append("record") }, { asked.append($0 == nil ? "picture" : "") })
        for keys in ["/link ", "/nagraj ", "/pdf "] { type(keys, in: view) }
        #expect(asked == ["link", "record", "picture"] && view.text.isEmpty)
    }

    @Test func theMenuStaysBesideTheCaretAndOnScreen() throws {
        let (view, coordinator, window) = try editor(String(repeating: "wiersz\n", count: 200))
        defer { withExtendedLifetime(coordinator) { window.isHidden = true } }
        // At the top, in the middle and at the bottom of the screen.
        for (place, below) in [(0, 60.0), (700, 400), (1393, 780)] {
            view.selectedRange = NSRange(location: place, length: 0)
            view.contentOffset.y = try #require(view.selectedTextRange.map { view.caretRect(for: $0.start).maxY }) - below
            view.layoutIfNeeded()
            type("/", in: view)
            let menu = view.slash.view
            #expect(menu.superview === view && view.bounds.contains(menu.frame) && !menu.frame.intersects(view.caretRect(for: view.selectedTextRange!.start)))
            delete(in: view)
            #expect(menu.superview == nil)
        }
    }

    @Test func theButtonChangesTheLineFromAnyPlaceInIt() throws {
        let (view, _, window) = try editor("- [ ] mleko\nchleb")
        defer { window.isHidden = true }
        view.selectedRange = NSRange(location: 2, length: 0)
        view.insert(try #require(Component.all().first { $0.id == "h2" }))
        #expect(view.text == "## mleko\nchleb" && view.selectedRange.location == 8)
    }

    @Test func returnAndDeleteFollowLists() throws {
        for (start, keys, expected) in [
            ("- [x] raz", "\n", "- [x] raz\n- [ ] "), ("- raz", "\ndwa\n\nkoniec", "- raz\n- dwa\nkoniec"), ("1. raz\n2. trzy", "", "1. raz\n2. trzy"),
            ("> cytat", "\ndalej\n\nkoniec", "> cytat\n> dalej\nkoniec"), ("zwykły", "\ntekst", "zwykły\ntekst")
        ] {
            let (view, coordinator, window) = try editor(start)
            // The text view does not keep its delegate.
            defer { withExtendedLifetime(coordinator) {} }
            view.selectedRange = NSRange(location: start.utf16.count, length: 0)
            type(keys, in: view)
            #expect(view.text == expected)
            window.isHidden = true
        }
        let (view, coordinator, window) = try editor("1. raz\n2. trzy\n3. cztery")
        defer { withExtendedLifetime(coordinator) { window.isHidden = true } }
        view.selectedRange = NSRange(location: 6, length: 0)
        type("\ndwa", in: view)
        #expect(view.text == "1. raz\n2. dwa\n3. trzy\n4. cztery")
        view.selectedRange = NSRange(location: 10, length: 0)
        delete(in: view)
        #expect(view.text == "1. raz\ndwa\n3. trzy\n4. cztery")
    }

    @Test func buttonsMarkTextAndCanBeUndone() throws {
        let (view, coordinator, window) = try editor("ważne słowo")
        defer { window.isHidden = true }
        var saved = ""
        coordinator.onChange = { saved = $0 }
        #expect(view.becomeFirstResponder())
        view.selectedRange = NSRange(location: 2, length: 0)
        view.wrap(in: "**")
        #expect(view.text == "**ważne** słowo" && saved == view.text)
        view.wrap(in: "**")
        #expect(view.text == "ważne słowo")
        view.toggleList()
        #expect(view.text == "- ważne słowo")
        #expect(view.undoManager?.canUndo == true)
        while view.undoManager?.canUndo == true { view.undoManager?.undo() }
        #expect(view.text == "ważne słowo")
    }

    @Test func theCaretStandsOnTheLetters() throws {
        let (view, coordinator, window) = try editor("# Tytuł\ntekst\n")
        defer { window.isHidden = true }
        for at in [3, 10, 14] {
            let rect = view.caretRect(for: try #require(view.position(from: view.beginningOfDocument, offset: at)))
            let font = at == 14 ? coordinator.engine.look.body : try #require(coordinator.engine.storage.attribute(.font, at: at, effectiveRange: nil) as? UIFont)
            #expect(abs(rect.height - (font.ascender - font.descender)) < 1)
            #expect(rect.minY > view.textContainerInset.top)
        }
        // The title and the links of the note have their places above and below the text.
        coordinator.textView.set(header: AnyView(Color.clear.frame(height: 100)), footer: AnyView(Color.clear.frame(height: 50)))
        view.layoutIfNeeded()
        #expect(view.textContainerInset.top == 120 && view.textContainerInset.bottom == 118)
    }

    @Test func aLongNoteStaysFast() throws {
        let (view, coordinator, window) = try editor(String(repeating: "- [ ] zadanie **ważne** z [[linkiem]]\n", count: 2000))
        defer { withExtendedLifetime(coordinator) { window.isHidden = true } }
        view.selectedRange = NSRange(location: view.text.utf16.count / 2, length: 0)
        type("a", in: view)
        view.layoutIfNeeded()
        let start = ContinuousClock.now
        for key in "bcdefghijk" {
            type(String(key), in: view)
            view.layoutIfNeeded()
        }
        let time = (ContinuousClock.now - start) / 10
        print("noter-timing iphone key \(time)")
        #expect(time < .milliseconds(60))
    }
}

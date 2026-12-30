import AppKit
import NoterCore
import Testing
@testable import Noter

struct QuickCaptureTests {
    private let today = "2026-12-30"

    @Test func aDateMakesATaskUnlessTheUserChoosesANote() {
        #expect(Capture.read("Send offer tomorrow 15:00", asTask: nil, today: today) == .task(QuickTask(text: "Send offer", due: "2026-12-31", time: "15:00")))
        #expect(Capture.read("Send offer tomorrow 15:00", asTask: false, today: today) == .note(title: "Send offer tomorrow 15:00", text: ""))
        #expect(Capture.read("Buy milk", asTask: true, today: today) == .task(QuickTask(text: "Buy milk", due: today, time: nil)))
        #expect(Capture.read("  \n ", asTask: true, today: today) == nil)
    }

    @Test func theFirstLineNamesTheNoteAndNothingIsLost() {
        #expect(Capture.read("Idea\nFirst\nSecond tomorrow", asTask: nil, today: today) == .note(title: "Idea", text: "First\nSecond tomorrow\n"))
        let long = String(repeating: "word ", count: 30).trimmingCharacters(in: .whitespaces)
        guard case .note(let title, let text) = Capture.read(long, asTask: nil, today: today) else { return #expect(Bool(false)) }
        #expect(title.count <= 60 && !title.hasSuffix(" ") && text == long + "\n")
        let unbroken = String(repeating: "x", count: 90)
        #expect(Capture.read(unbroken, asTask: nil, today: today) == .note(title: String(unbroken.prefix(60)), text: unbroken + "\n"))
    }

    @Test func theWindowIsReadyForWritingAtOnce() throws {
        let capture = QuickCapture(model: AppModel(), defaults: try #require(UserDefaults(suiteName: "noter-capture-\(UUID().uuidString)")))
        capture.open()
        defer { capture.close() }
        #expect(capture.panel?.firstResponder is NSTextView)
    }

    private func press(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    @Test func aShortcutNeedsAModifierAndIsRemembered() throws {
        #expect(Shortcut(try press("n", 45, [])) == nil)
        #expect(Shortcut(try press("n", 45, .option)) == nil)
        let chosen = try #require(Shortcut(try press("n", 45, [.command, .shift])))
        #expect(chosen.name.hasPrefix("⇧⌘"))
        let defaults = try #require(UserDefaults(suiteName: "noter-capture-\(UUID().uuidString)"))
        let capture = QuickCapture(model: AppModel(), defaults: defaults)
        #expect(capture.isOn && capture.shortcut == .standard)
        // Turned off, so that the test takes no keys from the user.
        capture.turn(on: false)
        capture.use(chosen)
        let again = QuickCapture(model: AppModel(), defaults: defaults)
        #expect(!again.isOn && again.shortcut == chosen)
    }
}

import XCTest

/// The way of a new user: the first screen, a folder on the iPhone, a note that is there after a restart.
final class SmokeTests: XCTestCase {
    @MainActor
    func testFirstNoteIsKept() {
        continueAfterFailure = false
        let app = XCUIApplication()
        // Hides the folder of an earlier run, so the app starts like a new one.
        app.launchArguments = ["-notesFolders", "none", "-language", "en"]
        app.launch()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "On this iPhone")).firstMatch.tap()
        XCTAssert(app.tabBars.buttons["Notes"].waitForExistence(timeout: 20))
        app.tabBars.buttons["Notes"].tap()

        let name = "Note \(Int.random(in: 1_000_000...9_999_999))"
        app.buttons["New Note"].firstMatch.tap()
        XCTAssert(app.textViews["Note text"].waitForExistence(timeout: 20))
        // The name is chosen, so typing replaces it; Return goes on to the text.
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 20), "No keyboard. Has the focus: \(app.descendants(matching: .any).matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch.debugDescription)")
        app.typeText(name + "\n")
        app.typeText("- [ ] milk\nbread")
        XCTAssertEqual(app.textViews["Note text"].value as? String, "- [ ] milk\n- [ ] bread")
        app.buttons["Hide keyboard"].tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssert(app.staticTexts[name].firstMatch.waitForExistence(timeout: 20))

        app.terminate()
        app.launchArguments = ["-language", "en"]
        app.launch()
        app.tabBars.buttons["Notes"].tap()
        app.staticTexts[name].firstMatch.tap()
        XCTAssert(app.textViews["Note text"].waitForExistence(timeout: 20))
        XCTAssertEqual(app.textViews["Note text"].value as? String, "- [ ] milk\n- [ ] bread")
    }
}

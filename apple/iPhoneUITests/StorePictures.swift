import XCTest

/// Walks through the app and keeps its screens for the App Store. Only `scripts/store-pictures.py` runs it, on notes that it has prepared.
final class StorePictures: XCTestCase {
    @MainActor
    func testScreens() throws {
        let setup = ProcessInfo.processInfo.environment
        guard let language = setup["NOTER_PICTURES"] else { throw XCTSkip("Only for the pictures of the store") }
        let note = setup["NOTER_PICTURES_NOTE"] ?? "", board = setup["NOTER_PICTURES_BOARD"] ?? ""
        continueAfterFailure = false
        let app = XCUIApplication()
        func launch(_ more: [String]) {
            app.launchArguments = ["-language", language, "-AppleLanguages", "(\(language))", "-AppleLocale", language == "pl" ? "pl_PL" : "en_GB"] + more
            app.launch()
        }
        func button(_ start: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch }
        func keep(_ name: String) {
            // Animations and the first drawing of a list.
            Thread.sleep(forTimeInterval: 1.5)
            let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot(), quality: .original)
            (picture.name, picture.lifetime) = (name, .keepAlways)
            add(picture)
        }
        func tab(_ index: Int) { app.tabBars.buttons.element(boundBy: index).tap() }

        launch(["-notesFolders", "none"])
        XCTAssert(button(language == "pl" ? "Na tym iPhonie" : "On this iPhone").waitForExistence(timeout: 20))
        keep("start")
        button(language == "pl" ? "Na tym iPhonie" : "On this iPhone").tap()
        XCTAssert(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        keep("today")
        tab(1)
        keep("calendar")
        tab(2)
        keep("notes")
        button(note).tap()
        XCTAssert(app.textViews.firstMatch.waitForExistence(timeout: 20))
        keep("note")
        app.navigationBars.buttons.firstMatch.tap()
        button(language == "pl" ? "Graf" : "Graph").tap()
        keep("graph")
        tab(3)
        button(board).tap()
        keep("board")
        launch(["-appearance", "dark"])
        tab(2)
        button(note).tap()
        keep("dark")
    }
}

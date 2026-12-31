import AppKit
import NoterCore
import SwiftUI
import Testing
@testable import Noter

@MainActor
struct BoardTests {
    static let text = """
    ---

    kanban-plugin: board

    ---

    ## Do zrobienia

    - [ ] Zadzwonić do [[Ola Nowak|Oli]] 📅 2026-12-30 🕒 15:00
    - [ ] Opis nowej wersji
    \t- [x] zebrać **zmiany**
    \t- [ ] napisać [tekst](Inna%20notatka.md)
    - [ ] Raz

    ## W toku

    - [ ] Dwa

    ## Zrobione

    **Complete**
    - [x] Trzy

    """

    private func board(_ text: String = BoardTests.text) -> BoardState { BoardState(document: Document(path: "Praca.md", text: text), model: AppModel()) }
    private func titles(_ state: BoardState) -> [[String]] { state.arranged.map { $0.cards.map(\.card.title) } }

    /// Columns 100 wide, cards 50 high, everything next to each other.
    private func layOut(_ state: BoardState) {
        state.frames[.board] = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        for column in state.columns {
            let x = 100 + CGFloat(column.index) * 100
            state.frames[.column(column.id)] = CGRect(x: x, y: 100, width: 100, height: 800)
            state.frames[.header(column.id)] = CGRect(x: x, y: 100, width: 100, height: 50)
            for card in column.cards { state.frames[.card(card.id)] = CGRect(x: x, y: 150 + CGFloat(card.index) * 50, width: 100, height: 50) }
        }
    }

    @Test func cardTextShowsLinksAndDates() throws {
        let now = try #require(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 29)))
        let shown = CardText.attributed("Do [[Ola Nowak#A|Oli]] 📅 2026-12-30 🕒 15:00\n\t- [x] **raz** [b](Inna%20notatka.md) @{2026-12-29}", now: now, language: .pl)
        #expect(String(shown.characters) == "Do Oli jutro 15:00\n\t✓ raz b dziś")
        let targets = shown.runs.compactMap(\.link).map(CardText.target)
        #expect(targets.map(\.name) == ["Ola Nowak", "Inna notatka.md"])
        #expect(targets.map(\.wiki) == [true, false])
        #expect(String(CardText.attributed("a [[b] 📅 2026-13-40 *c").characters) == "a [[b] 📅 2026-13-40 *c")
    }

    @Test func draggingShowsTheNewPlaceAndDroppingWritesIt() {
        let state = board()
        layOut(state)
        state.lift(at: CGPoint(x: 150, y: 270))
        #expect(state.drag?.cardID == "card Raz#1")
        state.drag(by: CGSize(width: 100, height: -110), pointer: CGPoint(x: 250, y: 160))
        #expect(titles(state) == [["Zadzwonić do Oli", "Opis nowej wersji"], ["Raz", "Dwa"], ["Trzy"]])
        #expect(state.document.text == Self.text)
        state.drop()
        state.clear()
        #expect(state.document.text.contains("## W toku\n\n- [ ] Raz\n- [ ] Dwa\n"))
        #expect(titles(state) == [["Zadzwonić do Oli", "Opis nowej wersji"], ["Raz", "Dwa"], ["Trzy"]])
    }

    @Test func columnsAreDraggedByTheirHeader() {
        let state = board()
        layOut(state)
        state.lift(at: CGPoint(x: 350, y: 120))
        state.drag(by: CGSize(width: -210, height: 0), pointer: CGPoint(x: 140, y: 120))
        state.drop()
        #expect(state.columns.map(\.title) == ["Zrobione", "Do zrobienia", "W toku"])
    }

    @Test func holdingAtAnEdgeScrolls() {
        let state = board()
        layOut(state)
        state.lift(at: CGPoint(x: 150, y: 170))
        state.drag(by: .zero, pointer: CGPoint(x: 990, y: 500))
        #expect(state.edge == .right)
        state.drag(by: .zero, pointer: CGPoint(x: 150, y: 880))
        #expect(state.edge == .down)
        state.drop()
        #expect(state.edge == nil)
    }

    @Test func returnAddsCardsOneAfterAnother() {
        let state = board()
        let column = state.columns[1].id
        state.write(.newCard(column))
        for name in ["jeden", "dwa"] {
            state.draft = name
            #expect(state.submit() == .field(.newCard(column)))
            #expect(state.field == .newCard(column) && state.draft.isEmpty)
        }
        #expect(state.submit() == nil)
        #expect(state.field == nil)
        #expect(state.columns[1].cards.map(\.card.text) == ["Dwa", "jeden", "dwa"])
        // After an edit the same card has the focus, although its text is new.
        state.write(.card("card jeden#1"))
        state.draft = "trzy"
        #expect(state.submit() == .card("card trzy#1"))
    }

    @Test func cardsMoveFromTheKeyboardMenu() throws {
        let state = board()
        var item = try #require(state.card("card Raz#1"))
        #expect(!state.canMove(item, .down) && !state.canMove(item, .left))
        state.move(item, .up)
        item = try #require(state.card(item.id))
        #expect(item.index == 1)
        state.move(item, .right)
        state.move(try #require(state.card(item.id)), .right)
        item = try #require(state.card(item.id))
        #expect(item.column == 2 && item.card.done)
        state.move(item, .left)
        #expect(state.card(item.id)?.card.done == false)
    }

    @Test func wordsBeingWrittenOutliveAChangeOfTheirCard() {
        let state = board()
        state.write(.card("card Dwa#1"))
        state.draft = "Dwa i pół"
        state.document.load(Self.text.replacing("- [ ] Dwa\n", with: ""))
        state.readText()
        #expect(state.draft == "Dwa i pół")
        state.finish()
        #expect(state.columns[0].cards.last?.card.text == "Dwa i pół")
    }

    /// On a real folder, with the real save.
    @Test func editsReachTheFileAndUndoKeepsOutsideChanges() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "noter-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "Praca.md")
        try Self.text.write(to: file, atomically: true, encoding: .utf8)
        try "tekst".write(to: folder.appending(path: "Ola Nowak.md"), atomically: true, encoding: .utf8)
        let data = try AppModel.dataFolder(for: folder)
        let remembered = UserDefaults.standard.string(forKey: Preference.vault)
        defer {
            UserDefaults.standard.set(remembered, forKey: Preference.vault)
            for path in [data, folder.path(percentEncoded: false)] { try? FileManager.default.removeItem(atPath: path) }
        }
        let model = AppModel()
        await model.open(folder)
        #expect(model.boards.map(\.title) == ["Praca"])
        #expect(model.visibleNotes.map(\.title) == ["Ola Nowak"])

        await model.show("Praca.md")
        #expect(model.place == .board("Praca.md"))
        while model.board == nil { await Task.yield() }
        let state = BoardState(document: try #require(model.board), model: model)
        let undo = UndoManager()
        state.undoManager = undo
        state.delete(try #require(state.card("card Dwa#1")))
        await model.saveNow()
        let deleted = Self.text.replacing("- [ ] Dwa\n", with: "")
        #expect(try String(contentsOf: file, encoding: .utf8) == deleted)

        // Someone else writes; the undo brings back only the card.
        try deleted.replacing("Trzy", with: "Cztery").write(to: file, atomically: true, encoding: .utf8)
        await model.refresh()
        // The folder watcher may be refreshing already; then this call only asks it to go once more.
        for _ in 0..<500 where model.board?.text.contains("Cztery") != true { try await Task.sleep(for: .milliseconds(10)) }
        state.readText()
        #expect(state.columns[2].cards.map(\.card.text) == ["Cztery"])
        undo.undo()
        let expected = Self.text.replacing("Trzy", with: "Cztery")
        for _ in 0..<200 where try String(contentsOf: file, encoding: .utf8) != expected { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try String(contentsOf: file, encoding: .utf8) == expected)
        #expect(undo.canRedo)
        while model.board?.text != expected { try await Task.sleep(for: .milliseconds(10)) }
        state.readText()

        // A note made from a card is linked in it and opens next to the board.
        let card = try #require(state.card("card Raz#1"))
        await model.show(try #require(await state.createNote(from: card)))
        #expect(model.document?.path == "Raz.md" && model.noteBeside && model.place == .board("Praca.md"))
        #expect(state.columns[0].cards.last?.card.text == "[[Raz]]")
        await model.saveNow()
        await model.move("Raz.md", to: "", title: "Nowa")
        #expect(model.document?.info?.backlinks.map(\.title) == ["Praca"])
        #expect(model.board?.text.contains("[[Nowa]]") == true)
        await model.move("Praca.md", to: "", title: "Dom")
        #expect(model.place == .board("Dom.md") && model.board?.path == "Dom.md" && model.noteBeside)
        await model.delete("Dom.md")
        #expect(model.place == .all && model.board == nil && !model.noteBeside)
    }

    @Test func wordsBecomeDatesOnCards() throws {
        let state = board()
        let tomorrow = Day.iso(adding: 1)
        state.write(.newCard(state.columns[0].id))
        for letter in "Zadzwoń @jutro " { state.draft.append(letter) }
        #expect(state.draft == "Zadzwoń 📅 \(tomorrow) ")
        state.finish()
        #expect(state.columns[0].cards.last?.card.text == "Zadzwoń 📅 \(tomorrow)")

        // Return ends the last word. An address is not a date.
        let card = try #require(state.columns[0].cards.last)
        state.write(.card(card.id))
        state.draft = "Zadzwoń do ola@jutro.pl @today"
        state.finish()
        #expect(state.columns[0].cards.last?.card.text == "Zadzwoń do ola@jutro.pl 📅 \(Day.iso())")

        // The name of a column stays as it is written.
        state.write(.newColumn)
        for letter in "Na @jutro " { state.draft.append(letter) }
        state.finish()
        #expect(state.columns.last?.title == "Na @jutro")
    }

    @Test func pinnedNotesStayFirst() async throws {
        let folder = try temporaryFolder()
        for name in ["Stara", "Nowa"] {
            try "Dwa słowa.\n".write(to: folder.appending(path: name + ".md"), atomically: true, encoding: .utf8)
            try await Task.sleep(for: .milliseconds(20))
        }
        let data = try AppModel.dataFolder(for: folder), remembered = UserDefaults.standard.string(forKey: Preference.vault)
        defer {
            UserDefaults.standard.set(remembered, forKey: Preference.vault)
            for path in [data, folder.path(percentEncoded: false)] { try? FileManager.default.removeItem(atPath: path) }
        }
        let model = AppModel()
        await model.open(folder)
        #expect(model.visibleNotes.map(\.title) == ["Nowa", "Stara"])
        await model.pin(model.visibleNotes[1])
        try await Task.sleep(for: .milliseconds(20))
        await model.show("Nowa.md")
        model.edited("Trzy inne słowa.\n")
        await model.saveNow()
        #expect(model.visibleNotes.map(\.title) == ["Stara", "Nowa"] && model.visibleNotes[0].pinned)
        #expect(model.document?.length == tr("Words: \(3) · Reading: \(1) min"))
        await model.pin(model.visibleNotes[0])
        #expect(model.visibleNotes.map(\.title) == ["Stara", "Nowa"] && !model.visibleNotes[0].pinned)
        #expect(try String(contentsOf: folder.appending(path: "Stara.md"), encoding: .utf8) == "Dwa słowa.\n")
    }
}

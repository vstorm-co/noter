import Foundation
import NoterCore
import Testing
@testable import NoterPhone

/// A place of its own for each test: documents of the app, a folder "elsewhere", settings.
@MainActor final class Place {
    let root = FileManager.default.temporaryDirectory.appending(path: "noter-\(UUID().uuidString)")
    let suite = "noter-\(UUID().uuidString)"
    let defaults: UserDefaults
    var elsewhere: URL { root.appending(path: "elsewhere/Notatki") }

    init(_ files: [String: String] = [:]) throws {
        defaults = try #require(UserDefaults(suiteName: suite))
        for folder in ["documents", "support", "elsewhere/Notatki"] { try FileManager.default.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true) }
        for (name, text) in files { try write(name, text) }
    }

    var group: AppGroup { AppGroup(folder: root.appending(path: "group")) }
    /// `cloud` is the container of iCloud Drive; nil when iCloud is off.
    func store(cloud: URL? = nil) -> VaultStore { VaultStore(defaults: defaults, documents: root.appending(path: "documents"), support: root.appending(path: "support"), container: { cloud }) }
    func write(_ name: String, _ text: String) throws { try text.write(to: elsewhere.appending(path: name), atomically: true, encoding: .utf8) }
    func text(_ name: String) throws -> String { try String(contentsOf: elsewhere.appending(path: name), encoding: .utf8) }

    func model(versions: any VersionSource = SystemVersions()) async -> PhoneModel {
        let model = PhoneModel(store: store(), versions: versions, group: group)
        await model.choose(elsewhere)
        return model
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suite)
    }
}

/// Versions that a sync service would have set aside.
nonisolated final class FakeVersions: VersionSource, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [(file: String, device: String?, text: String)]
    init(_ waiting: [(file: String, device: String?, text: String)]) { self.waiting = waiting }

    var left: Int { lock.withLock { waiting.count } }

    func unresolved(at file: URL) -> [OtherVersion] {
        lock.withLock { waiting }.filter { $0.file == file.lastPathComponent }.map { version in
            OtherVersion(device: version.device, text: { version.text }, resolve: { [self] in lock.withLock { waiting.removeAll { $0.file == version.file && $0.text == version.text } } })
        }
    }
}

@MainActor func eventually(_ condition: () throws -> Bool) async throws {
    for _ in 0..<500 where try !condition() { try await Task.sleep(for: .milliseconds(20)) }
    #expect(try condition())
}

@MainActor struct VaultTests {
    // MARK: The folder

    @Test func aPickedFolderOpensAgainThroughItsBookmark() async throws {
        let place = try Place(["Plan.md": "tekst"])
        defer { place.remove() }
        let first = await place.model()
        #expect(first.phase == .ready && first.notes.map(\.title) == ["Plan"])
        #expect(first.store.place == .elsewhere)

        let second = PhoneModel(store: place.store())
        await second.prepare()
        #expect(second.phase == .ready && second.notes.map(\.title) == ["Plan"])

        // A bookmark follows the folder, which a path would not.
        let moved = place.root.appending(path: "elsewhere/Inne")
        try FileManager.default.moveItem(at: place.elsewhere, to: moved)
        let third = PhoneModel(store: place.store())
        await third.prepare()
        #expect(third.phase == .ready && third.store.name == "Inne")
        #expect(third.notes.map(\.title) == ["Plan"])
    }

    @Test func aFolderKeepsItsHistoryAndAMissingOneIsAskedForAgain() async throws {
        let place = try Place()
        defer { place.remove() }
        let store = place.store()
        let mine = try store.create("Notes")
        store.keep(mine)
        let picked = try store.choose(place.elsewhere)
        store.keep(picked)
        #expect(picked.data != mine.data)
        #expect(try store.create("Notes").data == mine.data)
        #expect(try store.choose(place.elsewhere).data == picked.data)
        let reopened = try await place.store().reopen()
        #expect(reopened?.data == picked.data)
        // The index and history never land among the notes, which may be synced.
        #expect(!picked.data.contains("elsewhere"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: place.elsewhere.path()).isEmpty)

        try FileManager.default.removeItem(at: place.elsewhere)
        await #expect(throws: (any Error).self) { _ = try await place.store().reopen() }
    }

    @Test func aMissingFolderLeadsBackToTheFirstScreen() async throws {
        let place = try Place()
        defer { place.remove() }
        #expect(await place.model().phase == .ready)
        try FileManager.default.removeItem(at: place.elsewhere)
        let model = PhoneModel(store: place.store())
        await model.prepare()
        #expect(model.phase == .welcome && model.folderProblem != nil)
    }

    @Test func theFirstStartMakesAFolderOnThePhone() async throws {
        let place = try Place()
        defer { place.remove() }
        let model = PhoneModel(store: place.store())
        await model.prepare()
        #expect(model.phase == .welcome && model.folderProblem == nil)
        await model.createFolder()
        #expect(model.phase == .ready && model.store.place == .phone)
        #expect(model.notes.map(\.path) == [tr("Start here") + ".md"])
        await model.create(title: "Pierwsza")
        guard case .note(let note) = model.screens.last else { Issue.record("no note on screen"); return }
        #expect(note.path == "Pierwsza.md" && note.isNew)
        await model.show(note.path)
        await model.move(note.path, to: "", title: "Druga")
        #expect(note.path == "Druga.md" && model.document?.path == "Druga.md")
    }

    @Test func theFolderInICloudOpensAgainAndOnlyWithICloud() async throws {
        let place = try Place()
        defer { place.remove() }
        let cloud = place.root.appending(path: "cloud")
        try FileManager.default.createDirectory(at: cloud.appending(path: "Documents"), withIntermediateDirectories: true)
        try "z Maca\n".write(to: cloud.appending(path: "Documents/Plan.md"), atomically: true, encoding: .utf8)
        let first = PhoneModel(store: place.store(cloud: cloud))
        await first.prepare()
        await first.openCloud()
        #expect(first.phase == .ready && first.store.place == .cloud)
        // Notes that are there already get no lesson among them.
        #expect(first.notes.map(\.path) == ["Plan.md"])

        let again = PhoneModel(store: place.store(cloud: cloud))
        await again.prepare()
        #expect(again.phase == .ready && again.notes.count == 1)
        await again.createFolder()
        #expect(again.store.place == .phone && again.notes.isEmpty)
        await again.openCloud()
        #expect(again.store.place == .cloud && again.notes.count == 1)

        let signedOut = PhoneModel(store: place.store())
        await signedOut.prepare()
        #expect(signedOut.phase == .welcome && signedOut.folderProblem?.contains("iCloud") == true)
    }

    // MARK: Other writers

    @Test func twoWritersOfOneFileKeepBothChanges() async throws {
        let place = try Place(["Plan.md": "jeden\n\ndwa\n\ntrzy\n"])
        defer { place.remove() }
        let model = await place.model()
        await model.show("Plan.md")
        model.edited("jeden z iPhone'a\n\ndwa\n\ntrzy\n")
        try place.write("Plan.md", "jeden\n\ndwa\n\ntrzy z Maca\n")
        await model.saveNow()
        #expect(try place.text("Plan.md") == "jeden z iPhone'a\n\ndwa\n\ntrzy z Maca\n")
        #expect(model.document?.text == "jeden z iPhone'a\n\ndwa\n\ntrzy z Maca\n")

        model.edited("jeden po raz drugi\n\ndwa\n\ntrzy z Maca\n")
        try place.write("Plan.md", "jeden inaczej\n\ndwa\n\ntrzy z Maca\n")
        await model.saveNow()
        let document = try #require(model.document), conflict = try #require(document.conflict)
        #expect(try place.text("Plan.md") == "jeden inaczej\n\ndwa\n\ntrzy z Maca\n")
        await model.resolveConflict(in: document, with: SaveConflict.text(conflict.chunks, [0: .ours, 1: .ours]))
        #expect(document.conflict == nil)
        #expect(try place.text("Plan.md") == "jeden po raz drugi\n\ndwa\n\ntrzy z Maca\n")
    }

    @Test func aCoordinatedChangeFromOutsideArrivesOnItsOwn() async throws {
        let place = try Place(["Plan.md": "stare\n"])
        defer { place.remove() }
        let model = await place.model()
        await model.show("Plan.md")
        let file = place.elsewhere.appending(path: "Plan.md")
        try await Task.detached {
            var problem: NSError?
            NSFileCoordinator().coordinate(writingItemAt: file, error: &problem) { try? "nowe z innej aplikacji\n".write(to: $0, atomically: true, encoding: .utf8) }
            if let problem { throw problem }
        }.value
        try await eventually { model.document?.text == "nowe z innej aplikacji\n" }
        await model.pause()
    }

    @Test func aVersionFromAnotherDeviceIsMerged() async throws {
        let place = try Place(["Plan.md": "jeden\ndwa\n"])
        defer { place.remove() }
        let versions = FakeVersions([("Plan.md", "Mac", "jeden\ndwa\ntrzy\n")])
        let model = await place.model(versions: versions)
        #expect(try place.text("Plan.md") == "jeden\ndwa\ntrzy\n")
        #expect(versions.left == 0 && model.conflicted.isEmpty && model.message == nil)
    }

    @Test func differentVersionsWaitForAChoice() async throws {
        let place = try Place(["Plan.md": "wspólne\npo iPhonie\n"])
        defer { place.remove() }
        let versions = FakeVersions([("Plan.md", "Mac", "wspólne\npo Macu\n"), ("Plan.md", "iPad", "wspólne\npo iPadzie\n")])
        let model = await place.model(versions: versions)
        // Nothing is dropped or written until the user decides.
        #expect(versions.left == 2 && model.conflicted == ["Plan.md"] && model.message != nil)
        #expect(try place.text("Plan.md") == "wspólne\npo iPhonie\n")

        await model.show("Plan.md")
        let document = try #require(model.document)
        #expect(document.conflict?.names.theirs == "Mac")
        let first = try #require(document.conflict)
        await model.resolveConflict(in: document, with: SaveConflict.text(first.chunks, [:]))
        #expect(try place.text("Plan.md").contains("po iPhonie") && place.text("Plan.md").contains("po Macu"))
        #expect(versions.left == 1 && document.conflict?.names.theirs == "iPad")
        let second = try #require(document.conflict)
        await model.resolveConflict(in: document, with: SaveConflict.text(second.chunks, Dictionary(uniqueKeysWithValues: second.chunks.indices.map { ($0, .ours) })))
        #expect(versions.left == 0 && document.conflict == nil && model.conflicted.isEmpty)
        #expect(try !place.text("Plan.md").contains("po iPadzie"))
        // The version that was not chosen can still be found.
        #expect(await model.versions().contains { $0.reason == .unsaved })
    }

    @Test func aNoteThatIsNotDownloadedWaits() async throws {
        let place = try Place([".Plan.md.icloud": "", "Inna.md": "tekst"])
        defer { place.remove() }
        let model = await place.model()
        #expect(model.waiting == ["Plan.md"] && Set(model.notes.map(\.title)) == ["Plan", "Inna"])
        await model.show("Plan.md")
        #expect(model.document == nil)
        try FileManager.default.removeItem(at: place.elsewhere.appending(path: ".Plan.md.icloud"))
        try place.write("Plan.md", "już jest")
        await model.refresh()
        #expect(model.waiting.isEmpty)
        await model.show("Plan.md")
        #expect(model.document?.text == "już jest")
    }

    // MARK: Tasks and boards

    @Test func picturesAreCopiedAndSeveralKeepTheirOwnNames() async throws {
        let place = try Place(["Plan.md": "tekst"])
        defer { place.remove() }
        let model = await place.model()
        let (one, two) = (Data([1]), Data([2]))
        let lines = await model.attach([NewPicture(name: "a.png", data: one), NewPicture(name: "a.png", data: two)])
        let files = try FileManager.default.contentsOfDirectory(at: place.elsewhere.appending(path: "attachments"), includingPropertiesForKeys: nil)
        #expect(Set(try files.map { try Data(contentsOf: $0) }) == [one, two])
        #expect(lines?.split(separator: "\n").count == 2 && files.allSatisfy { lines?.contains("![[\($0.lastPathComponent)]]") == true })
        #expect(await model.attach([NewPicture(name: "../../b.png", data: one)])?.contains("/") != true)
    }

    @Test func theGraphFindsNotesUnderAFinger() async throws {
        let graph = GraphDrawing()
        graph.bounds = CGRect(x: 0, y: 0, width: 390, height: 700)
        let nodes = [GraphScene.Node(id: "a.md", title: "a", kind: .note, degree: 1), GraphScene.Node(id: "b.md", title: "b", kind: .note, degree: 1)]
        var scene = GraphScene()
        (scene.nodes, scene.links) = (nodes, [(0, 1)])
        var ready = false
        graph.show(scene, query: "", current: nil, calmly: true) { ready = true }
        try await eventually { ready }
        func place(_ index: Int) -> CGPoint {
            let point = graph.layout.positions[index] * graph.scale + graph.offset
            return CGPoint(x: point.x, y: point.y)
        }
        #expect(graph.fits && graph.bounds.contains(place(0)) && graph.bounds.contains(place(1)))
        #expect(graph.node(at: CGPoint(x: place(1).x + 12, y: place(1).y), reach: 24) == 1)
        #expect(graph.node(at: CGPoint(x: 2, y: 2), reach: 24) == nil)
        // What is between the fingers stays between them.
        let still = place(0)
        graph.zoom(by: 2, at: still)
        #expect(hypot(place(0).x - still.x, place(0).y - still.y) < 0.01 && !graph.fits)
        graph.pan(by: CGSize(width: 30, height: -10))
        #expect(graph.node(at: CGPoint(x: still.x + 30, y: still.y - 10), reach: 8) == 0)
    }

    @Test func aNewNameReachesEveryScreen() async throws {
        let place = try Place(["Plan.md": "tekst"])
        defer { place.remove() }
        let model = await place.model()
        for tab in [PhoneModel.Tab.today, .calendar, .notes, .boards] { model.tab = tab; model.push("Plan.md") }
        let around = FilePlace("Plan.md")
        model.screens.append(.graph(around: around))
        model.moved("Plan.md", to: "Praca/Plan.md")
        let paths = (model.today + model.calendar + model.library + model.boardScreens).compactMap { if case .note(let place) = $0 { place.path } else { nil } }
        #expect(paths == Array(repeating: "Praca/Plan.md", count: 4) && around.path == "Praca/Plan.md")
    }

    @Test func aDayInTheMonthShowsBothKinds() {
        let event = CalendarItem.event(CalendarEvent(id: "a", title: "a", start: .now, end: .now))
        let task = CalendarItem.task(DatedTask(path: "a.md", title: "a", task: Checkbox(line: 0, text: "a", done: false, due: nil, time: nil, repeats: nil, source: "a")))
        #expect(CalendarItem.dots(for: []) == [])
        #expect(CalendarItem.dots(for: [event, event, event, event]) == [false, false, false])
        #expect(CalendarItem.dots(for: [event, event, event, task]) == [false, false, true])
        #expect(CalendarItem.dots(for: [event, task, task, task]) == [false, true, true])
    }

    @Test func tasksAreAddedMovedAndCompleted() async throws {
        let place = try Place()
        defer { place.remove() }
        let model = await place.model(), today = Day.iso()
        #expect(await model.add(try #require(QuickTask.read("Oferta jutro 15:00", today: today))))
        #expect(model.tasks.first?.task.due == Day.iso(adding: 1) && model.tasks.first?.task.time == "15:00")
        let tasks = TodayTasks(model: model, pause: .zero)
        tasks.move(try #require(tasks.rows.first).item, to: today)
        await tasks.settle()
        #expect(model.tasks.first?.task.due == today)
        tasks.toggle(try #require(tasks.rows.first))
        await tasks.settle()
        #expect(try place.text(tasksNote()).contains("- [x] Oferta"))
        tasks.undo(try #require(tasks.notice).id)
        await tasks.settle()
        #expect(try place.text(tasksNote()).contains("- [ ] Oferta"))
    }

    @Test func aCarriedCardFindsItsPlaceAndGoesBackWhenItLeaves() async throws {
        let place = try Place(["Praca.md": "---\nkanban-plugin: board\n---\n\n## A\n\n- [ ] jeden\n- [ ] dwa\n\n## B\n\n- [ ] trzy\n"])
        defer { place.remove() }
        let model = await place.model()
        await model.openBoard("Praca.md")
        let state = BoardState(document: try #require(model.board), model: model)
        state.frames[.board] = CGRect(x: 0, y: 0, width: 390, height: 700)
        for (at, column) in state.columns.enumerated() {
            state.frames[.column(column.id)] = CGRect(x: 20 + at * 330, y: 0, width: 320, height: 600)
            for item in column.cards { state.frames[.card(item.id)] = CGRect(x: 30 + at * 330, y: 60 + item.index * 70, width: 300, height: 60) }
        }
        func carry(to point: CGPoint) {
            guard let start = state.drag?.start else { return }
            state.drag(by: CGSize(width: point.x - start.midX, height: point.y - start.midY), pointer: point)
        }
        state.lift(card: state.columns[0].cards[0].id)
        carry(to: CGPoint(x: 360, y: 150))
        #expect(state.edge == .right && state.hiddenColumn(.right) == state.columns[1].id)
        #expect(state.arranged.map { $0.cards.map(\.card.title) } == [["dwa"], ["trzy", "jeden"]])
        // Let go outside the board.
        state.clear()
        #expect(state.edge == nil && state.arranged == state.columns)
        state.lift(card: state.columns[0].cards[0].id)
        carry(to: CGPoint(x: 360, y: 150))
        state.drop()
        state.clear()
        #expect(state.columns.map { $0.cards.map(\.card.title) } == [["dwa"], ["trzy", "jeden"]])
        await model.saveNow()
        #expect(try place.text("Praca.md").contains("- [ ] trzy\n- [ ] jeden"))
    }

    @Test func aCardGoesToAnotherColumnAndBack() async throws {
        let place = try Place()
        defer { place.remove() }
        let model = await place.model()
        await model.createBoard("Dom")
        guard case .board(let board) = model.screens.last else { Issue.record("no board on screen"); return }
        await model.openBoard(board.path)
        let state = BoardState(document: try #require(model.board), model: model), undo = UndoManager()
        state.undoManager = undo
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        state.apply(.addCard(column: 0, text: "Malowanie"))
        undo.endUndoGrouping()
        undo.beginUndoGrouping()
        state.move(state.columns[0].cards[0], toColumn: 2)
        undo.endUndoGrouping()
        #expect(state.columns.map(\.cards.count) == [0, 0, 1])
        try await eventually { try place.text("Dom.md").contains("- [x] Malowanie") || place.text("Dom.md").contains("- [ ] Malowanie") }
        undo.undo()
        try await eventually { state.columns.map(\.cards.count) == [1, 0, 0] }
        await model.saveNow()
    }
}

import AppKit
import NoterCore
import Testing
@testable import Noter

struct SelectionTests {
    private static let files = ["A.md": "a\n", "B.md": "b [[A]]\n", "C.md": "---\ntags: [nowy]\n---\nc\n", "D.md": "d\n", "Praca/E.md": "e\n"]

    private func text(_ path: String, in folder: URL) -> String? { try? String(contentsOf: folder.appending(path: path), encoding: .utf8) }

    @Test func clicksChooseNotes() async throws {
        try await withVault(Self.files) { model, _ in
            let all = model.visibleNotes.map(\.path)
            await model.choose(all[0], adding: false, range: false)
            #expect(model.document?.path == all[0] && model.selection.isEmpty)
            await model.choose(all[2], adding: false, range: true)
            #expect(model.selectedNotes == Array(all[0...2]))
            // The start of a range stays where it was.
            await model.choose(all[1], adding: false, range: true)
            #expect(model.selectedNotes == Array(all[0...1]))
            await model.choose(all[3], adding: true, range: false)
            #expect(model.selectedNotes == [all[0], all[1], all[3]])
            #expect(model.document?.path == all[0])
            #expect(model.targets(of: all[3]).count == 3 && model.targets(of: all[2]) == [all[2]])
            await model.choose(all[3], adding: true, range: false)
            await model.choose(all[1], adding: true, range: false)
            #expect(model.selection.isEmpty)
            await model.choose(all[3], adding: true, range: false)
            model.place = .today
            #expect(model.selection.isEmpty)
        }
    }

    @Test func severalNotesMoveTogetherAndComeBack() async throws {
        try await withVault(Self.files) { model, folder in
            await model.show("A.md")
            model.edited("a zmienione\n")
            let name = "Praca"
            await model.move(["A.md", "D.md", "Praca/E.md"], to: "Praca")
            #expect(text("Praca/A.md", in: folder) == "a zmienione\n" && text("Praca/D.md", in: folder) == "d\n")
            #expect(model.document?.path == "Praca/A.md")
            #expect(model.message == tr("Moved to “\(name)”: \(2)."))
            let undo = try #require(model.undo)
            await undo()
            #expect(text("A.md", in: folder) == "a zmienione\n" && text("D.md", in: folder) == "d\n" && text("Praca/E.md", in: folder) == "e\n")
            #expect(text("B.md", in: folder) == Self.files["B.md"])
            #expect(model.document?.path == "A.md" && model.message == nil && model.undo == nil)
        }
    }

    @Test func whatCannotBeMovedStaysAndIsNamed() async throws {
        try await withVault(["A.md": "a\n", "B.md": "b\n", "Praca/A.md": "inna\n"]) { model, folder in
            let name = "A"
            await model.move(["A.md", "B.md"], to: "Praca")
            #expect(text("A.md", in: folder) == "a\n" && text("Praca/A.md", in: folder) == "inna\n" && text("Praca/B.md", in: folder) == "b\n")
            #expect(model.message?.contains(tr("Left as they were: \(name).")) == true && model.undo != nil)
            // Alone, the reason is worth more.
            await model.move(["A.md"], to: "Praca")
            #expect(model.message == tr("This name already exists: \(name)") && model.undo == nil)
        }
    }

    @Test func deletedNotesComeBackTogether() async throws {
        try await withVault(Self.files) { model, folder in
            await model.show("A.md")
            await model.delete(["A.md", "D.md"])
            #expect(model.document == nil && model.trash.count == 2 && text("A.md", in: folder) == nil)
            let undo = try #require(model.undo)
            await undo()
            #expect(model.trash.isEmpty && text("A.md", in: folder) == "a\n" && text("D.md", in: folder) == "d\n")
        }
    }

    @Test func undoTakesATagOnlyFromNotesThatGotIt() async throws {
        try await withVault(Self.files) { model, folder in
            let name = "nowy"
            await model.tag(["A.md", "C.md", "D.md"], with: "nowy")
            #expect(text("A.md", in: folder)?.contains("tags: [nowy]") == true && model.tags.first { $0.tag == "nowy" }?.notes == 3)
            #expect(model.message == tr("Given the tag “\(name)”: \(2)."))
            let undo = try #require(model.undo)
            await undo()
            #expect(text("A.md", in: folder) == "a\n" && text("D.md", in: folder) == "d\n" && text("C.md", in: folder) == Self.files["C.md"])
        }
    }

    @Test func addressOpensANoteAndNothingElse() async throws {
        try await withVault(Self.files) { model, folder in
            let found = await model.address(of: "Praca/E.md")
            let address = try #require(found)
            model.place = .today
            await model.open(address: address)
            #expect(model.document?.path == "Praca/E.md" && model.place == .all)
            await model.move(["Praca/E.md"], to: "")
            await model.show("A.md")
            await model.open(LinkTarget(name: address, wiki: false))
            #expect(model.document?.path == "E.md")
            await model.open(address: "noter://note/Nie%20ma.md")
            #expect(model.document?.path == "E.md" && model.message == tr("The link leads to a note that is not in this folder."))
            #expect(text("E.md", in: folder) == "e\n")
        }
    }
}

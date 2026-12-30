import Foundation
import NoterCore
import Testing
@testable import Noter

@Suite struct ShortcutTests {
    private func withModel(_ files: [String: String] = [:], _ test: (AppModel) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "noter-shortcuts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in files { try text.write(to: folder.appending(path: name), atomically: true, encoding: .utf8) }
        let saved = UserDefaults.standard.string(forKey: Preference.vault)
        let data = try AppModel.dataFolder(for: folder)
        defer {
            UserDefaults.standard.set(saved, forKey: Preference.vault)
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(atPath: data)
        }
        let model = AppModel()
        await model.open(folder)
        try await test(model)
    }

    @Test func aTaskIsUnderstoodAsInQuickAdd() async throws {
        try await withModel { model in
            let task = try await model.addTask(saying: "Call Ola tomorrow 15:00", today: "2026-12-30")
            #expect(task.text == "Call Ola" && task.due == "2026-12-31" && task.time == "15:00")
            #expect(model.dueToday("2026-12-30").isEmpty && model.dueToday("2026-12-31") == ["Call Ola"])
            await #expect(throws: ShortcutProblem.self) { try await model.addTask(saying: "  ") }
        }
    }

    @Test func textIsAddedBelowUnsavedWriting() async throws {
        try await withModel(["Ideas.md": "First\n"]) { model in
            await model.show("Ideas.md")
            model.edited("First\nBeing written")
            try await model.add("From Siri", toNoteAt: "Ideas.md")
            #expect(model.document?.body == "First\nBeing written\nFrom Siri\n")
            let text = try await model.run(.reading("Ideas.md")) { try $0.read(path: "Ideas.md") }
            #expect(text.hasSuffix("First\nBeing written\nFrom Siri\n"))
            await #expect(throws: ShortcutProblem.self) { try await model.add("x", toNoteAt: "Gone.md") }
            #expect(model.allNotes.count == 1)
        }
    }

    @Test func aNoteIsMadeWithoutLeavingTheOpenOne() async throws {
        try await withModel(["Ideas.md": "First\n"]) { model in
            await model.show("Ideas.md")
            let made = try await model.makeNote(titled: " Plan ", text: "Text")
            #expect(made.title == "Plan" && model.document?.path == "Ideas.md")
            await model.present(made.path)
            #expect(model.document?.path == made.path && model.document?.body == "Text\n")
        }
    }
}

import Foundation
import Testing
@testable import Noter

@Suite(.serialized) struct WelcomeTests {
    @Test func aNewFolderStartsWithOneNoteAndAnExistingOneIsLeftAlone() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "noter-welcome-\(UUID().uuidString)")
        let saved = UserDefaults.standard.string(forKey: Preference.vault)
        defer {
            UserDefaults.standard.set(saved, forKey: Preference.vault)
            if let data = try? AppModel.dataFolder(for: folder) { try? FileManager.default.removeItem(atPath: data) }
            try? FileManager.default.removeItem(at: folder)
        }
        let model = AppModel()
        await model.createVault(at: folder)
        #expect(model.allNotes.count == 1)
        #expect(model.document?.body.contains("- [ ] ") == true)

        let other = AppModel()
        await other.createVault(at: folder)
        #expect(other.vault == nil && other.message != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).filter { $0.hasSuffix(".md") }.count == 1)
    }

    @Test func buttonsJoinWhileReadingDownAndPartOnTheWayBack() async {
        let proxy = EditorProxy()
        func settle() async { for _ in 0..<5 { await Task.yield() } }
        proxy.scrolled(to: 30)
        await settle()
        #expect(!proxy.readingDown)
        proxy.scrolled(to: 200)
        await settle()
        #expect(proxy.readingDown)
        proxy.scrolled(to: 197)
        await settle()
        #expect(proxy.readingDown)
        proxy.scrolled(to: 150)
        await settle()
        #expect(!proxy.readingDown)
    }
}

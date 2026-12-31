import AppKit
import NoterCore
import PDFKit
import Testing
@testable import Noter

struct FilesTests {
    private func outside(_ files: [String: Data]) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "noter-files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, data) in files { try data.write(to: folder.appending(path: name)) }
        return folder
    }

    private func picture(_ size: NSSize) throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4,
                                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    @Test func filesLiveInFoldersWithoutANote() async throws {
        let other = try outside(["Umowa.docx": Data("a".utf8), "Dane.csv": Data("1,2".utf8)])
        defer { try? FileManager.default.removeItem(at: other) }
        try await withVault(["Praca/Plan.md": "tekst\n"]) { model, folder in
            model.place = .folder("Praca")
            await model.show("Praca/Plan.md")
            await model.add([other.appending(path: "Umowa.docx"), other.appending(path: "Dane.csv")], to: model.currentFolder)
            #expect(Set(model.visibleFiles.map(\.path)) == ["Praca/Umowa.docx", "Praca/Dane.csv"])
            #expect(model.message != nil && model.document != nil)
            model.panel = .history
            #expect(model.shownPanel == .history)

            await model.show(file: "Praca/Umowa.docx")
            #expect(model.openFile?.name == "Umowa.docx" && model.document == nil)
            // A file has no versions; the panel is back with the next note.
            #expect(model.shownPanel == nil)
            await model.move("Praca/Umowa.docx", to: "", title: "Umowa 2027")
            #expect(model.openFile?.path == "Umowa 2027.docx")
            await model.delete("Umowa 2027.docx")
            #expect(model.openFile == nil)
            #expect(model.trash.count == 1)
            #expect(FileManager.default.fileExists(atPath: other.appending(path: "Umowa.docx").path(percentEncoded: false)))

            await model.show("Praca/Plan.md")
            #expect(model.shownPanel == .history)
            model.place = .today
            #expect(model.shownPanel == nil)

            // A file that is gone does not stop the others.
            await model.add([other.appending(path: "brak.txt"), other.appending(path: "Umowa.docx")], to: "")
            #expect(model.message?.contains("brak.txt") == true)
            #expect(model.files.contains { $0.path == "Umowa.docx" })
        }
    }

    @Test func filesPutIntoANoteKeepTheirOrder() async throws {
        let other = try outside(["b.png": picture(NSSize(width: 4, height: 4)), "a.zip": Data("z".utf8)])
        defer { try? FileManager.default.removeItem(at: other) }
        try await withVault(["Plan.md": ""]) { model, folder in
            await model.show("Plan.md")
            let editor = EditorCoordinator()
            model.editor.textView = editor.textView
            await model.attach([other.appending(path: "b.png"), other.appending(path: "a.zip")])
            #expect(editor.textView.string == "![[b.png]]\n[[a.zip]]\n")
            #expect(model.files.isEmpty)
        }
    }

    @Test func aNoteBecomesAPDFWithItsPicturesWhole() async throws {
        let body = (1...60).map { "Zdanie numer \($0) z polskimi znakami: zażółć gęślą jaźń.\n" }.joined(separator: "\n")
        try await withVault(["Plan.md": "---\nstatus: szkic\n---\n## Część\n\n- [x] Gotowe\n- [ ] Do zrobienia\n\n![[a.png]]\n\n\(body)\n![[a.png]]\n"]) { model, folder in
            try picture(NSSize(width: 800, height: 700)).write(to: folder.appending(path: "a.png"))
            await model.refresh()
            let file = folder.appending(path: "wynik.pdf")
            await model.export("Plan.md", as: .pdf, to: file)
            #expect(model.message == nil)
            let document = try #require(PDFDocument(url: file))
            #expect(document.pageCount >= 3)
            let text = try #require(document.string)
            #expect(text.contains("Plan") && text.contains("Zdanie numer 60") && text.contains("zażółć gęślą jaźń"))
            #expect(!text.contains("status:") && !text.contains("- [x]"))

            await model.export("Plan.md", as: .markdown, to: folder.appending(path: "kopia.md"))
            #expect(try String(contentsOf: folder.appending(path: "kopia.md"), encoding: .utf8).hasPrefix("---\nstatus: szkic"))
        }
    }

    @Test func theTitleIsPrintedOnce() {
        #expect(PrintedNote.text(title: "Plan", body: "\n# Plan\ntekst") == "# Plan\ntekst")
        #expect(PrintedNote.text(title: "Plan", body: "tekst") == "# Plan\n\ntekst")
        #expect(PrintedNote.pictures(in: "a ![[x.png]] i ![b](y.pdf)\n").map(\.name).sorted() == ["x.png", "y.pdf"])
    }
}

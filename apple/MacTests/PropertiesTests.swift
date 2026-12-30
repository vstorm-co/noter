import Foundation
import NoterCore
import Testing
@testable import Noter

struct PropertiesTests {
    @Test func cardFieldsKeepTheirNames() {
        for field in CardField.own + [.preview, .note("status")] { #expect(CardField(field.id) == field) }
        #expect(CardField("unknown") == nil)
    }

    @Test func aDescriptionCanBeginWithAList() {
        #expect(String(CardText.attributed("- [x] a\n- [ ] b", isDescription: true).characters) == "✓ a\n○ b")
    }

    @Test func pillsFollowTheChosenFields() throws {
        let text = "---\nkanban-plugin: board\n---\n## A\n- [ ] [[Plan]] opis 📅 2020-01-02 🔼 #dom\n\t- [x] a\n\t- [ ] b\n"
        let card = try #require(readBoard(text: text).columns.first?.cards.first)
        let item = CardItem(id: "1", column: 0, index: 0, card: card)
        let note = CardNote(target: "Plan", path: "Plan.md", preview: "Tekst", properties: readProperties(text: "---\nstatus: szkic\n---\n").properties)
        func pills(_ fields: Set<CardField>) -> [String] {
            CardView(item: item, details: CardDetails(fields: fields, notes: ["Plan": note])) {}.pills.map(\.text)
        }
        #expect(pills([.steps, .tags, .note("status")]) == ["1/2", "#dom", "szkic"])
        #expect(pills([.checkbox]) == [])
        #expect(CardView(item: item, details: CardDetails()) {}.pills.first { $0.id == "date" }?.strong == true)
    }

    @Test func aNewNoteStartsWithTheTemplateOfItsFolderAndTakesProperties() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "noter-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appending(path: "Praca"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appending(path: "templates"), withIntermediateDirectories: true)
        try "---\nstatus: szkic\n---\n# {{title}}\n".write(to: folder.appending(path: "templates/Spotkanie.md"), atomically: true, encoding: .utf8)
        let model = AppModel()
        await model.open(folder)
        await model.setTemplate("templates/Spotkanie.md", of: "Praca")
        #expect(model.folderTemplates == [FolderTemplate(folder: "Praca", template: "templates/Spotkanie.md")])
        model.place = .folder("Praca")
        await model.create(title: "Ola")
        let document = try #require(model.document)
        #expect(document.path == "Praca/Ola.md")
        #expect(document.text.hasSuffix("# Ola\n"))

        await model.addProperty("klient")
        model.edit(.set(name: "klient", values: ["Vstorm"], list: false))
        await model.saveNow()
        let properties = readProperties(text: try String(contentsOf: folder.appending(path: "Praca/Ola.md"), encoding: .utf8)).properties
        #expect(properties.first { $0.name == "klient" }?.values == ["Vstorm"])
        #expect(properties.first { $0.name == "status" }?.values == ["szkic"])
        #expect(!properties.contains { $0.name == "template-for" })
        #expect(model.knownProperties.contains { $0.name == "klient" && $0.values == ["Vstorm"] })
        let status = try #require(properties.first { $0.name == "status" })
        #expect(model.suggestions(for: status, typed: "") == [])
    }
}

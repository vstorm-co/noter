import Foundation
import NoterCore
import Testing
import UIKit
@testable import NoterPhone

/// What other apps share waits outside the notes until Noter puts it there through the core.
@MainActor struct InboxTests {
    private func share(_ title: String, _ text: String, pictures: [String] = [], note: String? = nil, vault: String? = nil) -> InboxItem {
        InboxItem(action: .share(.init(title: title, text: text, pictures: pictures, note: note, vault: vault)))
    }

    @Test func whatWasSharedBeforeAFolderWasChosenBecomesANote() async throws {
        let place = try Place()
        defer { place.remove() }
        try place.group.inbox.put(share("Przepis", "[Zupa](https://example.com)"))
        let model = await place.model()
        #expect(try place.text("Przepis.md").hasSuffix("[Zupa](https://example.com)\n"))
        #expect(place.group.inbox.items().isEmpty)
        #expect(model.message?.contains("Przepis") == true)
        // A name without a letter is not a name of a file, and one that is taken gets a number.
        try place.group.inbox.put(share("???", "a"))
        try place.group.inbox.put(share("Przepis", "b"))
        await model.resume()
        #expect(place.group.inbox.items().isEmpty && model.notes.count == 3)
    }

    @Test func textGoesToTheEndOfAChosenNoteAlsoWhenItIsOpen() async throws {
        let place = try Place(["Plan.md": "tekst"])
        defer { place.remove() }
        let model = await place.model()
        await model.show("Plan.md")
        model.edited("tekst dopisany")
        let vault = try #require(place.group.snapshot()?.vault)
        try place.group.inbox.put(share("", "z sieci", note: "Plan.md", vault: vault))
        await model.resume()
        #expect(try place.text("Plan.md") == "tekst dopisany\nz sieci\n")
        #expect(model.document?.body == "tekst dopisany\nz sieci\n")
        // The note is gone, or the notes are in another folder now: it is kept in a new one.
        try place.group.inbox.put(share("Stara", "x", note: "Nie ma.md", vault: vault))
        try place.group.inbox.put(share("Obca", "y", note: "Plan.md", vault: "inny"))
        await model.resume()
        #expect(try place.text("Stara.md").hasSuffix("x\n") && place.text("Obca.md").hasSuffix("y\n"))
        #expect(try place.text("Plan.md") == "tekst dopisany\nz sieci\n")
    }

    @Test func picturesAreAddedOnceEvenWhenTheNoteFailsTheFirstTime() async throws {
        let place = try Place()
        defer { place.remove() }
        let heic = place.root.appending(path: "IMG_1.heic"), png = place.root.appending(path: "Rysunek.png")
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 20)).image { $0.fill(CGRect(x: 0, y: 0, width: 40, height: 20)) }
        try #require(image.heicData()).write(to: heic)
        try #require(image.pngData()).write(to: png)
        let model = await place.model()
        try place.group.inbox.put(share("Zdjęcia", "", pictures: ["IMG_1.heic", "Rysunek.png"]), files: [heic, png])
        // Only the new note cannot be written: its folder is locked, the one for pictures is not.
        try FileManager.default.createDirectory(at: place.elsewhere.appending(path: "attachments"), withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: place.elsewhere.path())
        await model.resume()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: place.elsewhere.path())
        #expect(place.group.inbox.items().count == 1 && model.message != nil)
        await model.resume()
        #expect(place.group.inbox.items().isEmpty)
        #expect(try place.text("Zdjęcia.md").hasSuffix("![[IMG_1.jpg]]\n![[Rysunek.png]]\n"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: place.elsewhere.appending(path: "attachments").path()).sorted() == ["IMG_1.jpg", "Rysunek.png"])
        #expect(UIImage(contentsOfFile: place.elsewhere.appending(path: "attachments/IMG_1.jpg").path())?.size == CGSize(width: 40 * image.scale, height: 20 * image.scale))
    }

    @Test func aTaskCompletedInTheWidgetReachesItsNote() async throws {
        let today = Day.iso(), late = Day.iso(adding: -2)
        let place = try Place(["Plan.md": "- [ ] Oferta 📅 \(today) 🕒 15:00\n- [ ] Podlać 🔁 every day 📅 \(late)\n- [ ] Później 📅 \(Day.iso(adding: 1))\n- [ ] Zmieni się 📅 \(today)\n"])
        defer { place.remove() }
        let model = await place.model(), group = place.group
        #expect(group.rows(on: today).map(\.task.text) == ["Podlać", "Oferta", "Zmieni się"])
        #expect(group.rows(on: Day.iso(adding: 1)).count == 4)
        for row in group.rows(on: today) { try group.toggle(row.id) }
        #expect(group.rows(on: today).map(\.done) == [true, true, true])
        // Tapped once more: it was not done after all.
        try group.toggle(group.rows(on: today)[1].id)
        #expect(group.rows(on: today).map(\.done) == [true, false, true])
        try group.toggle(group.rows(on: today)[1].id)

        // Meanwhile another device adds a line above and changes one of the tasks.
        try place.write("Plan.md", "Nowa linia\n" + place.text("Plan.md").replacing("Zmieni się", with: "Zmieniło się"))
        await model.resume()
        let text = try place.text("Plan.md")
        #expect(text.contains("- [x] Oferta") && text.contains("- [x] Podlać") && text.contains("- [ ] Podlać 🔁 every day 📅 \(Day.iso(adding: -1))"))
        #expect(text.contains("- [ ] Zmieniło się") && model.message?.contains("Zmieni się") == true)
        #expect(group.inbox.items().isEmpty && group.rows(on: today).map(\.task.text) == ["Podlać", "Zmieniło się"])
    }

    @Test func aCompletedTaskWaitsForItsFolder() async throws {
        let place = try Place(["Plan.md": "- [ ] Oferta 📅 \(Day.iso())\n"])
        defer { place.remove() }
        let model = await place.model()
        try place.group.toggle(try #require(place.group.rows(on: Day.iso()).first).id)
        await model.createFolder()
        #expect(place.group.inbox.items().count == 1)
        await model.choose(place.elsewhere)
        #expect(try place.group.inbox.items().isEmpty && place.text("Plan.md").contains("- [x] Oferta"))
    }

    @Test func aWidgetStartsATaskOrANote() async throws {
        let place = try Place(["Plan.md": "a"])
        defer { place.remove() }
        let first = await place.model()
        await first.saveNow()
        // The tap starts the app, which has not opened the folder yet.
        let model = PhoneModel(store: place.store())
        await model.start(.note)
        #expect(model.tab == .notes && model.library.count == 1 && model.notes.count == 2)
        model.showsSettings = true
        await model.start(.task)
        #expect(model.tab == .today && model.addsTask && !model.showsSettings)
    }

    @Test func halfOfAThingIsNeverFiled() throws {
        let place = try Place()
        defer { place.remove() }
        let inbox = place.group.inbox
        #expect(throws: (any Error).self) { try inbox.put(share("A", "a", pictures: ["brak.png"]), files: [place.root.appending(path: "brak.png")]) }
        #expect(inbox.items().isEmpty)
        // The extension was ended while it was writing.
        let left = inbox.folder.appending(path: ".\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        inbox.removeLeftovers()
        #expect(FileManager.default.fileExists(atPath: left.path()))
        inbox.removeLeftovers(before: .distantFuture)
        #expect(!FileManager.default.fileExists(atPath: left.path()))
    }

    @Test func extensionsSeeTheNotesOfTheOpenFolder() async throws {
        let place = try Place(["Plan.md": "a"])
        defer { place.remove() }
        try FileManager.default.createDirectory(at: place.elsewhere.appending(path: "templates"), withIntermediateDirectories: true)
        try place.write("templates/Wzor.md", "b")
        let model = await place.model()
        #expect(place.group.snapshot()?.notes == [.init(path: "Plan.md", title: "Plan")])
        _ = await model.newNote(in: "", title: "Nowa", text: "c")
        await model.pause()
        #expect(Set(place.group.snapshot()?.notes.map(\.title) ?? []) == ["Plan", "Nowa"])
    }

    @Test func sharedPagesAndTextsReadWell() throws {
        let page = try #require(URL(string: "https://example.com/a_(b)"))
        let web = SharedText.compose(name: "Zupa [przepis]", texts: [], links: [page])
        #expect(web.title == "Zupa [przepis]" && web.text == "[Zupa przepis](https://example.com/a_(b%29)")
        #expect(SharedText.compose(name: nil, texts: [], links: [page]).text == "https://example.com/a_(b)")
        #expect(SharedText.compose(name: nil, texts: ["Patrz https://example.com/a_(b)"], links: [page]).text == "Patrz https://example.com/a_(b)")
        let quote = SharedText.compose(name: "Pierwsza\nDruga", texts: ["Pierwsza\nDruga"], links: [])
        #expect(quote.title == "Pierwsza" && quote.text == "Pierwsza\nDruga")
        #expect(SharedText.compose(name: nil, texts: [], links: []).text.isEmpty)
    }
}

import AppKit
import JavaScriptCore
import Network
import NoterCore
import os
import Testing
@testable import Noter

nonisolated private struct FakeNotes: NotesSource {
    var problem: ImportProblem?
    func folders() async throws -> [NotesFolder] {
        if let problem { throw problem }
        return [NotesFolder(id: "f1", path: "Praca", notes: ["1", "2"], locked: 1), NotesFolder(id: "f2", path: "Praca/Oferty", notes: ["2", "gone"], locked: 0),
                NotesFolder(id: "f3", path: "Ostatnio usunięte", notes: ["3"], locked: 0), NotesFolder(id: "f4", path: "Pusty", notes: [], locked: 0)]
    }
    func notes(_ ids: [String], space: URL) async throws -> [AppleNote] {
        let file = space.appending(path: "0-0")
        try Data("pdf".utf8).write(to: file)
        return ids.filter { $0 != "gone" }.map {
            AppleNote(id: $0, title: "Notatka \($0)", html: "<div>Treść \($0)</div>", created: 1_700_000_000_000, modified: 1_750_000_000_500.7,
                      files: $0 == "1" ? [.init(name: "umowa.pdf", path: file.path(percentEncoded: false))] : [], lost: $0 == "2" ? 1 : 0)
        }
    }
}

/// Answers on a port of this Mac, so that the real network stack and its rules take part.
nonisolated private final class LocalServer: Sendable {
    let listener: NWListener
    let requests = OSAllocatedUnfairLock(initialState: [String]())

    init(answer: @escaping @Sendable (String) -> (Int, String)) async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        self.listener = listener
        listener.newConnectionHandler = { [requests] connection in
            connection.start(queue: .global())
            @Sendable func read(_ before: Data) {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, _, _ in
                    let all = before + (data ?? Data())
                    let text = String(decoding: all, as: UTF8.self)
                    let length = text.firstMatch(of: #/(?i)content-length: (\d+)/#).flatMap { Int($0.1) } ?? 0
                    guard let head = all.range(of: Data("\r\n\r\n".utf8)), all.count - head.upperBound >= length else { return read(all) }
                    requests.withLock { $0.append(text) }
                    let (status, body) = answer(text)
                    connection.send(content: Data("HTTP/1.1 \(status) X\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8), completion: .contentProcessed { _ in connection.cancel() })
                }
            }
            read(Data())
        }
        await withCheckedContinuation { done in
            listener.stateUpdateHandler = { if case .ready = $0 { listener.stateUpdateHandler = nil; done.resume() } }
            listener.start(queue: .global())
        }
    }
    var address: URL { URL(string: "http://127.0.0.1:\(listener.port?.rawValue ?? 0)")! }
}

@Suite(.serialized) struct EverydayTests {
    private func disk(_ folder: URL, _ name: String) -> String? { try? String(contentsOf: folder.appending(path: name), encoding: .utf8) }

    // MARK: Day

    @Test func aPlaceInTheCalendarSaysDayAndHour() throws {
        #expect(CalendarView.time(at: 0) == "00:00" && CalendarView.time(at: CalendarView.hour * 9.5) == "09:30")
        #expect(CalendarView.time(at: CalendarView.hour * 9.6) == "09:30" && CalendarView.time(at: -50) == "00:00" && CalendarView.time(at: 9999) == "23:45")
        let day = Day.date("2027-01-04")
        let task = Checkbox(line: 0, text: "x", done: false, due: "2026-12-30", time: "15:00", repeats: nil, source: "")
        #expect(CalendarView.Drop.day(day).schedule(task) == ("2027-01-04", "15:00"))
        #expect(CalendarView.Drop.allDay(day).schedule(task) == ("2027-01-04", nil))
        #expect(CalendarView.Drop.hour(day, "08:15").schedule(task) == ("2027-01-04", "08:15"))
    }

    @Test func aTaskMovedToAnHourCanBePutBack() async throws {
        let text = "- [ ] Raz 📅 \(Day.iso())\n"
        try await withVault(["a.md": text]) { model, folder in
            let change = try #require(await model.schedule(model.tasks[0], to: Day.iso(), at: "09:30"))
            #expect(disk(folder, "a.md") == "- [ ] Raz 📅 \(Day.iso()) 🕒 09:30\n" && model.tasks[0].task.time == "09:30")
            #expect(await model.undo(change))
            #expect(disk(folder, "a.md") == text)
        }
    }

    /// The model keeps seven days, and a week on the screen can be any week.
    @Test func laterDaysHaveTheirTasksToo() async throws {
        let (far, farther) = (Day.iso(adding: 40), Day.iso(adding: 42))
        try await withVault(["a.md": "- [ ] Raz 📅 \(far)\n- [ ] Dwa 📅 \(far)\n"]) { model, folder in
            let tasks = TodayTasks(model: model, pause: .seconds(60))
            #expect(tasks.rows.isEmpty)
            await tasks.show(until: farther)
            #expect(tasks.rows.map(\.item.task.text) == ["Raz", "Dwa"])
            tasks.move(tasks.rows[0].item, to: farther)
            await tasks.settle()
            #expect(tasks.rows.map(\.item.task.text) == ["Dwa", "Raz"])
            tasks.undo(try #require(tasks.notice).id)
            await tasks.settle()
            #expect(tasks.rows.map(\.item.task.due) == [far, far])
            await tasks.show(until: Day.iso())
            #expect(tasks.rows.isEmpty)
        }
    }

    // MARK: Apple Notes

    @Test func chosenFoldersAreCopiedOnce() async throws {
        try await withVault([:]) { model, folder in
            let notes = NotesImport(source: FakeNotes())
            notes.look()
            await notes.settle()
            #expect(notes.state == .choosing && notes.folders.map(\.id) == ["f1", "f2", "f3"] && notes.chosen == ["f1", "f2"])
            notes.copy(into: model)
            await notes.settle()
            #expect(notes.state == .finished(.init(added: 2, locked: 1, failed: 1, lostFiles: 1)))
            let first = try #require(disk(folder, "Apple Notes/Praca/Notatka 1.md"))
            #expect(first.contains("Treść 1") && first.contains("![[umowa.pdf]]") && disk(folder, "attachments/umowa.pdf") == "pdf")
            // The note was listed in both folders and belongs to the inner one.
            #expect(disk(folder, "Apple Notes/Praca/Oferty/Notatka 2.md") != nil && disk(folder, "Apple Notes/Praca/Notatka 2.md") == nil)
            notes.look()
            await notes.settle()
            notes.copy(into: model)
            await notes.settle()
            #expect(notes.state == .finished(.init(known: 2, locked: 1, failed: 1)))
        }
    }

    @Test func aRefusedPermissionIsExplained() async {
        let notes = NotesImport(source: FakeNotes(problem: .denied))
        notes.look()
        await notes.settle()
        #expect(notes.state == .failed(.denied))
        notes.close()
        #expect(notes.state == .idle)
    }

    /// The script runs against a stand-in: Apple Notes itself would ask the user and show their notes.
    @Test func theScriptFindsPlacesAndSkipsWhatHasNoFile() throws {
        let context = try #require(JSContext())
        context.evaluateScript(AppleNotesSource.script)
        context.evaluateScript("""
        const list = (items, more) => Object.assign(() => items, more);
        const folder = (id, name, inner, ids, locked) => ({ id: () => id, name: () => name, folders: list(inner), notes: { id: () => ids, passwordProtected: () => locked } });
        const inner = folder('i', 'A/B', [], ['3'], [false]);
        const outer = folder('o', 'Praca', [inner], ['1', '2'], [false, true]);
        const attachment = name => ({ name: () => { if (name === null) throw new Error('none'); return name; } });
        const note = { name: () => 'T', body: () => '<div>x</div>', creationDate: () => new Date(5), modificationDate: () => new Date(6),
                       attachments: () => [attachment('a.pdf'), attachment('b.PNG'), attachment(null), attachment('Tabela'), attachment('zly.zip')] };
        const Path = text => text;
        const Application = () => ({ accounts: () => [{ folders: () => [outer, inner] }], notes: { byId: id => { if (id === 'gone') throw new Error('gone'); return note; } },
                                     save: (what, to) => { if (what.name() === 'zly.zip') throw new Error('no'); } });
        """)
        let run = try #require(context.objectForKeyedSubscript("run"))
        let folders = try JSONDecoder().decode([NotesFolder].self, from: Data(try #require(run.call(withArguments: [["folders"]])?.toString()).utf8))
        #expect(folders == [NotesFolder(id: "o", path: "Praca", notes: ["1"], locked: 1), NotesFolder(id: "i", path: "Praca/A-B", notes: ["3"], locked: 0)])
        let notes = try JSONDecoder().decode([AppleNote].self, from: Data(try #require(run.call(withArguments: [["notes", "/tmp", "1", "gone"]])?.toString()).utf8))
        #expect(notes.count == 1 && notes[0].files.map(\.name) == ["a.pdf"] && notes[0].files[0].path == "/tmp/0-0" && notes[0].lost == 1 && notes[0].modified == 6)
    }

    // MARK: Language models

    @Test func ollamaIsAskedOnThisMacWithRoomForTheWholeText() async throws {
        let server = try await LocalServer { request in
            if request.hasPrefix("GET /api/tags") {
                return (200, #"{"models":[{"name":"big:cloud"},{"name":"far","remote_host":"https://ollama.com"},{"name":"bielik:11b"}]}"#)
            }
            return (200, #"{"message":{"role":"assistant","content":"{\"summary\":\"S\",\"next_steps\":[]}"},"done_reason":"stop"}"#)
        }
        defer { server.listener.cancel() }
        let defaults = try #require(UserDefaults(suiteName: "noter-language-test"))
        defer { defaults.removePersistentDomain(forName: "noter-language-test") }
        let settings = LanguageSettings(ollama: Ollama(address: server.address), defaults: defaults)
        let accounts = Accounts(keys: FakeKeys(), defaults: defaults)
        settings.use(.ollama)
        #expect(throws: LocalModelProblem.noModel) { try settings.languageModel(accounts) }
        await settings.findModels(accounts)
        #expect(settings.found == .models(["bielik:11b"]) && settings.model == "bielik:11b")
        let writer = try settings.writer(accounts)
        let long = [Speech(start: 0, end: 1, text: String(repeating: "słowo ", count: 4000), speaker: .me)]
        #expect(try await writer(long) == MeetingSummary(text: "S"))
        let sent = try #require(server.requests.withLock { $0.last })
        let body = try #require(try JSONSerialization.jsonObject(with: Data(sent[sent.range(of: "\r\n\r\n")!.upperBound...].utf8)) as? [String: Any])
        #expect((body["options"] as? [String: Any])?["num_ctx"] as? Int == 16_384 && body["format"] is [String: Any] && body["stream"] as? Bool == false)
        let endless = [Speech(start: 0, end: 1, text: String(repeating: "słowo ", count: 20_000), speaker: .me)]
        // Two parts and then one answer from both, instead of a text that Ollama would cut without saying so.
        #expect(try await writer(endless) == MeetingSummary(text: "S"))
        #expect(server.requests.withLock { $0.count } == 5)
        #expect(LanguageSettings(defaults: defaults).service == .ollama)
    }

    @Test func aMissingOllamaIsNotAnEmptyList() async throws {
        let defaults = try #require(UserDefaults(suiteName: "noter-language-test-2"))
        defer { defaults.removePersistentDomain(forName: "noter-language-test-2") }
        let server = try await LocalServer { _ in (500, "") }
        let settings = LanguageSettings(ollama: Ollama(address: server.address), defaults: defaults)
        let accounts = Accounts(keys: FakeKeys(), defaults: defaults)
        settings.use(.ollama)
        await settings.findModels(accounts)
        #expect(settings.found == .problem(LocalModelProblem.failed(status: 500).localizedDescription))
        server.listener.cancel()
        try await Task.sleep(for: .milliseconds(50))
        await settings.findModels(accounts)
        #expect(settings.found == .problem(LocalModelProblem.notRunning.localizedDescription))
    }

    @Test func ollamaDownloadsAModelThatWasChosen() async throws {
        let defaults = try testDefaults()
        let server = try await LocalServer { request in
            if request.hasPrefix("GET /api/tags") { return (200, #"{"models":[{"name":"qwen3.5:4b"},{"name":"gemma4:e4b"}]}"#) }
            return (200, "{\"status\":\"pulling\",\"total\":10,\"completed\":5}\n" + (request.contains("gemma4:e4b") ? "{\"status\":\"success\"}\n" : "{\"error\":\"no space left\"}\n"))
        }
        defer { server.listener.cancel() }
        let (settings, accounts) = (LanguageSettings(ollama: Ollama(address: server.address), defaults: defaults), Accounts(keys: FakeKeys(), defaults: defaults))
        settings.use(.ollama)
        let good = try #require(OllamaChoice.all.first { $0.id == "gemma4:e4b" })
        settings.download(good, accounts)
        #expect(settings.downloads[good.id] == 0)
        await settings.finishDownload(of: good.id)
        #expect(settings.model == good.id && settings.downloads.isEmpty && settings.downloadProblem == nil)
        let bad = try #require(OllamaChoice.all.first { $0.id == "qwen3.5:4b" })
        settings.download(bad, accounts)
        await settings.finishDownload(of: bad.id)
        #expect(settings.model == good.id && settings.downloadProblem == LocalModelProblem.notDownloaded.localizedDescription)
        #expect(good.fits(memory: 16 << 30) && OllamaChoice.all.last?.fits(memory: 16 << 30) == false)
    }

    // MARK: Pictures

    @Test func searchFindsTheTextOfAPicture() async throws {
        let image = NSImage(size: NSSize(width: 700, height: 160), flipped: false) { area in
            NSColor.white.setFill()
            area.fill()
            ("Paragon Żabka 42,10" as NSString).draw(at: NSPoint(x: 30, y: 50), withAttributes: [.font: NSFont.systemFont(ofSize: 48), .foregroundColor: NSColor.black])
            return true
        }
        let data = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init)?.representation(using: .png, properties: [:]))
        try await withVault(["Zakupy.md": "![[zdjecie.png]]\n", "Inna.md": "nic\n"]) { model, _ in
            _ = try await model.run { try $0.addAttachment(fileName: "zdjecie.png", data: data) }
            await model.refresh()
            // The first reading loads a model of the system, which took over ten seconds on a busy build machine.
            for _ in 0..<600 where try await !model.run({ try $0.unreadPictures(limit: 1) }).isEmpty { try await Task.sleep(for: .milliseconds(100)) }
            #expect(await model.search("zabka").map(\.path) == ["Zakupy.md"])
        }
    }
}

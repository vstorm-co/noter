import Foundation
import NoterCore
import Testing
@testable import Noter

/// Two folders and the real server. It is built with `cargo build -p noter-sync-server`; without it the test is skipped.
@Suite(.serialized) struct EncryptedSyncTests {
    nonisolated private static let server = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../core/target/debug/noter-sync-server").standardizedFileURL
    nonisolated private static let isBuilt = FileManager.default.isExecutableFile(atPath: server.path(percentEncoded: false))
    private static let password = "only for the tests, long"
    private static let port = 18_480

    private func withServer(_ work: (String) async throws -> Void) async throws {
        let data = FileManager.default.temporaryDirectory.appending(path: "noter-server-\(UUID().uuidString)")
        let process = Process()
        process.executableURL = Self.server
        process.environment = ["NOTER_SYNC_PASSWORD": Self.password, "NOTER_SYNC_DATA": data.path(percentEncoded: false), "NOTER_SYNC_LISTEN": "127.0.0.1:\(Self.port)"]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        defer {
            process.terminate()
            process.waitUntilExit()
            try? FileManager.default.removeItem(at: data)
        }
        let address = "http://127.0.0.1:\(Self.port)"
        let health = try #require(URL(string: address + "/health"))
        for _ in 0..<100 {
            if let (_, answer) = try? await URLSession.shared.data(from: health), (answer as? HTTPURLResponse)?.statusCode == 200 { return try await work(address) }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("the server did not start")
    }

    private func disk(_ folder: URL, _ name: String) -> String? { try? String(contentsOf: folder.appending(path: name), encoding: .utf8) }

    @Test(.enabled(if: EncryptedSyncTests.isBuilt), .timeLimit(.minutes(1))) func aSecondDeviceJoinsAndBothGetTheNotes() async throws {
        try await withServer { address in
            try await withVault(["a.md": "Pierwsza\n"]) { first, here in
                try await withVault(["b.md": "Druga\n"]) { second, there in
                    let (mac, other) = (EncryptedSync(notes: first, keys: FakeKeys()), EncryptedSync(notes: second, keys: FakeKeys()))
                    await mac.create(server: address, password: "not the right password", name: "Mac")
                    #expect(!mac.isOn && mac.problem != nil && mac.words == nil)
                    await mac.create(server: address, password: Self.password, name: "Mac")
                    #expect(mac.problem == nil && mac.words?.split(separator: " ").count == 24)
                    // Nothing leaves before the words are written down.
                    await mac.sync()
                    #expect(mac.status?.lastSyncMs == nil)
                    mac.wordsAreSafe()
                    await sync(mac)

                    await mac.offerCode()
                    await other.join(code: try #require(mac.code).code, name: "Drugi")
                    await mac.waitForDevice()
                    #expect(mac.request?.name == "Drugi" && mac.request?.checkNumber == other.joining?.checkNumber)
                    await mac.approve()
                    await other.waitForApproval()
                    #expect(other.isOn && other.joining == nil && other.problem == nil)
                    await sync(other)
                    #expect(disk(there, "a.md") == "Pierwsza\n" && second.notes.contains { $0.path == "a.md" })
                    await sync(mac)
                    #expect(disk(here, "b.md") == "Druga\n")
                    #expect(mac.devices.map(\.name).sorted() == ["Drugi", "Mac"])

                    await other.turnOff()
                    #expect(!other.isOn && disk(there, "a.md") != nil)
                    await other.join(code: "to nie jest kod", name: "Drugi")
                    #expect(other.joining == nil && other.problem == tr("This is not a code from Noter."))
                    await mac.turnOff(deletingServerCopy: true)
                    #expect(!mac.isOn && mac.problem == nil)
                }
            }
        }
    }

    /// A round that began by itself may be running, and then `sync` returns at once.
    private func sync(_ sync: EncryptedSync) async {
        for _ in 0..<2 {
            await sync.sync()
            while sync.syncing { try? await Task.sleep(for: .milliseconds(20)) }
        }
        await sync.sync()
    }
}

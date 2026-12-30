import Foundation
import Testing
@testable import Noter

struct AgentsTests {
    private func command(_ tool: String, readOnly: Bool) throws -> String {
        let vault = URL(filePath: "/tmp/Moje 'notatki'", directoryHint: .notDirectory)
        return try #require(Tool(name: "", command: tool, logo: "x").notesCommand(vault: vault, readOnly: readOnly))
    }

    @Test func theCommandQuotesTheFolderAndNamesTheServerInTheApp() throws {
        let vault = #"'/tmp/Moje '\''notatki'\'''"#
        let claude = try command("claude", readOnly: false)
        #expect(claude.hasPrefix("claude mcp add -s user noter -- '/"))
        #expect(claude.hasSuffix("/Contents/Helpers/noter-mcp' \(vault)"))
        #expect(try command("codex", readOnly: true).hasPrefix("codex mcp add noter -- '/"))
        #expect(try command("codex", readOnly: true).hasSuffix("noter-mcp' --read-only \(vault)"))
        // Gemini CLI takes the program first and only then the mark.
        #expect(try command("gemini", readOnly: true).hasPrefix("gemini mcp add -s user noter '/"))
        #expect(try command("gemini", readOnly: true).hasSuffix("noter-mcp' -- --read-only \(vault)"))
        #expect(Tool.shell.notesCommand(vault: URL(filePath: "/tmp"), readOnly: false) == nil)
    }

    @Test func theAppContainsTheServer() {
        let server = Bundle.main.bundleURL.appending(path: Tool.notesServer).path(percentEncoded: false)
        #expect(FileManager.default.isExecutableFile(atPath: server))
    }
}

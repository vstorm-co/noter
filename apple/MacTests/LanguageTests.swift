import Foundation
import Testing
@testable import Noter

struct LanguageTests {
    @Test func everyTextHasAPolishTranslation() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let table = try #require(NSDictionary(contentsOf: sources.appending(path: "Shared/Resources/pl.lproj/Localizable.strings")) as? [String: String])
        var known = Set<String>()
        for key in table.keys { known.insert(key.replacing(#/%(@|lld|u)|\$\{\w+\}/#, with: "%")) }
        var used = Set<String>()
        // The apps and extensions have one table, so a text may be used in only one of them.
        for folder in ["Mac", "Shared", "iPhone", "Group", "Share", "Widgets"] {
            for file in try FileManager.default.contentsOfDirectory(at: sources.appending(path: folder), includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
                let code = try String(contentsOf: file, encoding: .utf8)
                for part in code.components(separatedBy: "tr(\"").dropFirst() { used.insert(Self.key(part)) }
                // The system reads the texts of shortcuts itself, so they do not go through `tr`.
                guard file.lastPathComponent == "Shortcuts.swift" else { continue }
                for found in code.matches(of: #/(?:Resource = |Representation = |itle: |Dialog: |dialog: |\? |Description\(|Summary\(|case \.no\w+: )"/#) {
                    let key = Self.key(String(code[found.range.upperBound...]))
                    if key.contains(where: \.isLetter) { used.insert(key) }
                }
            }
        }
        #expect(used.count > 100)
        #expect(used.subtracting(known).sorted() == [])
        #expect(known.subtracting(used).sorted() == [])
    }

    /// The literal up to its closing quote, with `%` for each value put into it.
    private static func key(_ code: String) -> String {
        var (key, depth, escaped) = ("", 0, false)
        for character in code {
            if depth > 0 {
                depth += character == "(" ? 1 : character == ")" ? -1 : 0
            } else if escaped {
                escaped = false
                if character == "(" { depth = 1; key += "%" }
            } else if character == "\\" {
                escaped = true
            } else if character == "\"" {
                break
            } else {
                key.append(character)
            }
        }
        return key
    }

    @Test func textFollowsTheChosenLanguage() {
        let count = 3
        #expect(tr("Trash", in: .en) == "Trash")
        #expect(tr("Trash", in: .pl) == "Kosz")
        #expect(tr("Conflicts: \(count)", in: .en) == "Conflicts: 3")
        #expect(tr("Conflicts: \(count)", in: .pl) == "Konflikty: 3")
        #expect(tr("Open \("Codex")", in: .pl) == "Otwórz Codex")
    }
}

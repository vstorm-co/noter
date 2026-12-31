import NoterCore
import Observation

/// The open note. The body is edited apart from the properties; together they are the file.
@Observable
final class Document {
    var path: String
    var frontmatter: String
    var body: String
    /// The file as last read or written: what a save is compared with.
    @ObservationIgnored var base: String
    var info: NoteInfo?
    /// Recordings without a transcript when the note was last read or written.
    var recordings: [String] = []
    var conflict: SaveConflict?

    init(path: String, text: String) {
        let parts = splitNote(text: text)
        (self.path, base, frontmatter, body) = (path, text, parts.frontmatter, parts.body)
    }

    var text: String { frontmatter + body }
    var folder: String { path.contains("/") ? String(path[..<path.lastIndex(of: "/")!]) : "" }
    var title: String { NotesModel.title(of: path) }

    /// How long the note is, from when it was last read or written. Counting on each key press would slow writing down.
    var length: String? {
        info.flatMap { $0.words == 0 ? nil : tr("Words: \(Int($0.words)) · Reading: \(Int($0.minutes)) min") }
    }

    func load(_ text: String) {
        write(text)
        base = text
    }

    /// New writing: it differs from the file until it is saved.
    func write(_ text: String) {
        let parts = splitNote(text: text)
        (frontmatter, body) = (parts.frontmatter, parts.body)
    }
}

nonisolated struct SaveConflict: Equatable, Sendable {
    struct Other: Equatable, Sendable {
        let text: String
        let device: String?
    }

    let onDisk: String
    let chunks: [MergeChunk]
    /// Set when the note is not in conflict with new writing but with its version from another device.
    var other: Other?

    /// Names of the two sides for the user.
    @MainActor var names: (ours: String, theirs: String) {
        other.map { (tr("Current version"), $0.device ?? tr("Other device")) } ?? (tr("Yours"), tr("From disk"))
    }

    @MainActor var detail: String {
        other == nil ? tr("Choose what stays. Your version is also saved in the history.") : tr("Choose what stays. Both versions are also saved in the history.")
    }

    /// Whose lines stay in one place of a conflict.
    enum Choice { case ours, theirs, both }

    static func text(_ chunks: [MergeChunk], _ choices: [Int: Choice]) -> String {
        chunks.enumerated().flatMap { index, chunk -> [String] in
            switch chunk {
            case .agreed(let text): [text]
            case .conflict(_, let ours, let theirs):
                switch choices[index] ?? .both {
                case .ours: [ours]
                case .theirs: [theirs]
                case .both: [ours, theirs]
                }
            }
        }.joined(separator: "\n")
    }
}

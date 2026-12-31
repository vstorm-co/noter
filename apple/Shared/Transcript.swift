import Foundation

nonisolated enum Speaker: Hashable, Sendable {
    /// The microphone.
    case me
    /// The sound of the Mac: everyone else in a call.
    case others
    /// Told apart by a service, counted from 1.
    case person(Int)

    var name: String {
        switch self {
        case .me: tr("Me")
        case .others: tr("Others")
        case .person(let number): tr("Speaker \(number)")
        }
    }
}

/// Something one person said, with seconds from the start of the recording.
nonisolated struct Speech: Equatable, Sendable {
    var start: TimeInterval
    var end: TimeInterval
    var text: String
    /// Nil when one microphone heard everybody and nothing tells them apart.
    var speaker: Speaker?
}

nonisolated struct MeetingSummary: Equatable, Sendable {
    struct Topic: Equatable, Sendable { let title: String; let points: [String] }
    struct Step: Equatable, Sendable {
        let text: String
        var owner = ""
        /// A day as `2026-12-31`, or empty.
        var due = ""
    }

    let text: String
    var topics: [Topic] = []
    var decisions: [String] = []
    var questions: [String] = []
    var nextSteps: [Step] = []
}

/// How a recording, its transcript and its summary look in a note. Everything is plain Markdown.
nonisolated enum RecordingText {
    /// The name says when, down to a second, so that two recordings never share it.
    static func fileName(at date: Date) -> String { tr("Recording \(stamp(date, "yyyy-MM-dd HH.mm.ss"))") + ".m4a" }

    /// The day in the name of a recording, for words such as "tomorrow" in it.
    static func day(of name: String) -> String? { name.firstMatch(of: #/\d{4}-\d\d-\d\d/#).map { String($0.0) } }

    static func noteTitle(at date: Date) -> String { tr("Meeting \(stamp(date, "yyyy-MM-dd HH.mm"))") }

    private static func stamp(_ date: Date, _ format: String) -> String {
        let formatter = DateFormatter()
        (formatter.locale, formatter.dateFormat) = (Locale(identifier: "en_US_POSIX"), format)
        return formatter.string(from: date)
    }

    static func markdown(_ speeches: [Speech]) -> String {
        speeches.map { speech in
            let mark = [speech.start.clock, speech.speaker?.name].compactMap(\.self).joined(separator: " · ")
            return "**\(mark)** \(oneLine(speech.text))"
        }
        .joined(separator: "\n\n")
    }

    /// Words from a service must not start a heading, a task or another block of the note.
    private static func oneLine(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    // MARK: Changes of a note

    static func adding(recording name: String, at date: Date, to note: String) -> String {
        let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Language.current.locale))
        let start = note.trimmingCharacters(in: .newlines)
        return (start.isEmpty ? "" : start + "\n\n") + "## \(tr("Recording \(time)"))\n\n![[\(name)]]\n"
    }

    static func adding(transcript speeches: [Speech], of name: String, to note: String) -> String {
        inserting("### \(tr("Transcript"))\n\n\(markdown(speeches))", below: name, in: note)
    }

    static func adding(summary: MeetingSummary, of name: String, to note: String) -> String {
        let overview = summary.text.split(separator: "\n").map { oneLine(String($0)) }.filter { !$0.isEmpty }
        let lists = summary.topics.map { ($0.title, $0.points) } + [(tr("Decisions"), summary.decisions), (tr("Open questions"), summary.questions)]
        let blocks = overview + lists.flatMap { title, points -> [String] in
            let (title, points) = (item(title).replacing("*", with: ""), points.map(item).filter { !$0.isEmpty })
            guard !points.isEmpty else { return [] }
            return (title.isEmpty ? [] : ["**\(title)**"]) + [points.map { "- \($0)" }.joined(separator: "\n")]
        }
        let note = blocks.isEmpty ? note : inserting("### \(tr("Summary"))\n\n\(blocks.joined(separator: "\n\n"))", below: name, in: note)
        return adding(steps: summary.nextSteps.compactMap(task), to: note)
    }

    /// Text of a list, without signs that would make it something else.
    private static func item(_ text: String) -> String { oneLine(text).replacing(#/^(?:[-*+•>]\s+|#+\s+|\[[ xX]?\]\s*)+/#, with: "") }

    private static func task(_ step: MeetingSummary.Step) -> String? {
        let (text, owner) = (item(step.text), item(step.owner))
        guard !text.isEmpty else { return nil }
        // The tasks are in the notes of the person who recorded, so only others are named.
        let isOwn = owner.isEmpty || Language.allCases.contains { tr("Me", in: $0).lowercased() == owner.lowercased() } || text.localizedCaseInsensitiveContains(owner)
        let due = step.due.wholeMatch(of: #/\d{4}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01])/#) == nil ? "" : " 📅 \(step.due)"
        return text + (isOwn ? "" : " (\(owner))") + due
    }

    private static func inserting(_ block: String, below name: String, in note: String) -> String {
        var lines = note.components(separatedBy: "\n")
        guard let link = lines.firstIndex(where: { recording(in: $0) == name }) else {
            return note.trimmingCharacters(in: .newlines) + "\n\n![[\(name)]]\n\n\(block)\n"
        }
        lines.insert(contentsOf: ["", block], at: link + 1)
        if link + 3 >= lines.count { lines.append("") }
        return lines.joined(separator: "\n")
    }

    private static func adding(steps: [String], to note: String) -> String {
        guard !steps.isEmpty else { return note }
        let tasks = steps.map { "- [ ] \($0)" }
        var lines = note.components(separatedBy: "\n")
        guard let heading = lines.firstIndex(where: { isHeading($0, "Next steps") }) else {
            return note.trimmingCharacters(in: .newlines) + "\n\n## \(tr("Next steps"))\n\n\(tasks.joined(separator: "\n"))\n"
        }
        let end = lines[(heading + 1)...].firstIndex { $0.hasPrefix("#") && $0.drop { $0 == "#" }.first == " " } ?? lines.count
        // The empty checkbox of a new meeting note is there to be filled in.
        if let empty = lines[(heading + 1)..<end].lastIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "- [ ]" }) {
            lines.replaceSubrange(empty...empty, with: tasks)
            return lines.joined(separator: "\n")
        }
        let last = lines[heading..<end].lastIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? heading
        lines.insert(contentsOf: (last == heading ? [""] : []) + tasks, at: last + 1)
        return lines.joined(separator: "\n")
    }

    // MARK: Reading a note

    /// Recordings in the note that have no transcript under them yet.
    static func withoutTranscript(in note: String) -> [String] {
        guard note.contains(".m4a]]") else { return [] }
        let lines = note.components(separatedBy: "\n")
        return lines.indices.compactMap { index in
            guard let name = recording(in: lines[index]) else { return nil }
            let below = lines[(index + 1)...].prefix { recording(in: $0) == nil }
            return below.contains { isHeading($0, "Transcript") } ? nil : name
        }
    }

    /// Only files made by Noter: in them the left side is the microphone and the right side is the Mac.
    private static func recording(in line: String) -> String? {
        line.firstMatch(of: #/!\[\[(?:attachments/)?((?:Recording|Nagranie) \d{4}-\d\d-\d\d \d\d\.\d\d\.\d\d[^\]|/]*\.m4a)\]\]/#).map { String($0.1) }
    }

    /// The note may have been made while Noter spoke the other language.
    private static func isHeading(_ line: String, _ title: String.LocalizationValue) -> Bool {
        guard line.hasPrefix("#") else { return false }
        let text = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
        return Language.allCases.contains { tr(title, in: $0) == text }
    }
}

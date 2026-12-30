import Foundation
import NoterCore

extension CalendarEvent {
    static func time(_ date: Date) -> String { date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Language.current.locale)) }

    /// "Wed, 30 Dec, 15:00–16:00".
    var when: String {
        let style = Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(Language.current.locale)
        if allDay { return start.formatted(style) }
        return "\(start.formatted(style)), \(Self.time(start))–\(Self.time(end))"
    }

    var noteTitle: String { "\(title.isEmpty ? tr("Meeting") : title) \(Day.iso(start))" }

    /// What a meeting note begins with, below the template of its folder.
    func noteText(after last: LastMeeting?) -> String {
        var lines = [([when, place].compactMap(\.self)).joined(separator: " · "), ""]
        if !people.isEmpty { lines += ["**\(tr("People")):** " + people.joined(separator: ", "), ""] }
        if let last {
            lines += ["**\(tr("Last time")):** [[\(last.link)]]", ""]
            // Not checkboxes: the tasks live in the last note, and the same one in two places would have to be done twice.
            if !last.open.isEmpty { lines += ["**\(tr("Still open")):**", ""] + last.open.map { "- \($0)" } + [""] }
        }
        return lines.joined(separator: "\n") + "\n" + Self.emptyMeeting
    }

    static var emptyMeeting: String { "## \(tr("Notes"))\n\n\n## \(tr("Next steps"))\n\n- [ ] \n" }
}

/// The note of the previous meeting with the same name.
struct LastMeeting: Equatable {
    let link: String
    let open: [String]
}

extension NotesModel {
    private static func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// The name of a file cannot hold every character of a title, so only letters and digits are compared.
    func meetingNote(for event: CalendarEvent) -> String? {
        let wanted = Self.plain(event.noteTitle)
        return allNotes.first { Self.plain($0.title) == wanted }?.path
    }

    /// The note of this meeting with what the last one left open. It is not opened.
    func newMeetingNote(for event: CalendarEvent) async -> String? {
        await saveNow()
        var last: LastMeeting?
        if let path = lastMeetingNote(before: event) {
            // A note that cannot be read is no reason to have none for today.
            last = try? await run(.reading(path)) { LastMeeting(link: try $0.linkTarget(path: path), open: openTasks(text: try $0.read(path: path))) }
        }
        return await newNote(in: tr("Meetings"), title: event.noteTitle, text: event.noteText(after: last))
    }

    /// Notes of meetings end with their day, so the last one before this has the highest name.
    func lastMeetingNote(before event: CalendarEvent) -> String? {
        let (name, today) = (Self.plain(event.title), Self.plain(Day.iso(event.start)))
        guard !name.isEmpty else { return nil }
        return allNotes.compactMap { note -> (day: String, path: String)? in
            let title = Self.plain(note.title)
            guard title.hasPrefix(name) else { return nil }
            let day = String(title.dropFirst(name.count))
            return day.count == today.count && day.allSatisfy(\.isNumber) && day < today ? (day, note.path) : nil
        }
        .max { $0.day < $1.day }?.path
    }

    /// Writes a note without opening it. The text comes after the template of the folder.
    func newNote(in folder: String, title: String, text: String) async -> String? {
        let standard = Self.addsStandardProperties
        let path = await attempt(.writing([folder])) { core in
            let path = try core.createNote(folder: folder, title: title, start: .ofFolder, standard: standard)
            let base = try core.read(path: path)
            _ = try core.save(path: path, base: base, text: base + text)
            return path
        }
        await reload()
        return path
    }
}

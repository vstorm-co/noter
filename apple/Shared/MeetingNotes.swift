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
    var noteText: String {
        var lines = [([when, place].compactMap(\.self)).joined(separator: " · "), ""]
        if !people.isEmpty { lines += ["**\(tr("People")):** " + people.joined(separator: ", "), ""] }
        return lines.joined(separator: "\n") + "\n" + Self.emptyMeeting
    }

    static var emptyMeeting: String { "## \(tr("Notes"))\n\n\n## \(tr("Next steps"))\n\n- [ ] \n" }
}

extension NotesModel {
    private static func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// The name of a file cannot hold every character of a title, so only letters and digits are compared.
    func meetingNote(for event: CalendarEvent) -> String? {
        let wanted = Self.plain(event.noteTitle)
        return allNotes.first { Self.plain($0.title) == wanted }?.path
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

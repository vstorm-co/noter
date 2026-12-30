import Foundation

extension NotesModel {
    static func fileName(of path: String) -> String { path.split(separator: "/").last.map(String.init) ?? path }

    /// A name for a picture that has none of its own.
    static func pictureName(_ type: String, at time: Date = .now) -> String {
        let stamp = time.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)", timeZone: .current, calendar: .current))
        return tr("Image \(stamp)") + "." + type
    }

    /// Copies a file into the notes and returns the Markdown that shows it.
    func addAttachment(_ name: String, _ data: Data) async -> String? {
        guard let path = await attempt(.writing(["attachments"]), { try $0.addAttachment(fileName: name, data: data) }) else { return nil }
        return await attempt { try $0.linkTo(path: path) }
    }
}

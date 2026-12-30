import Foundation
import NoterCore

/// One row of a comparison of two versions.
enum DiffRow {
    case line(DiffLine)
    /// This many unchanged lines are left out.
    case gap(Int)

    /// Long unchanged parts are folded: only two lines around each change stay.
    static func folded(_ lines: [DiffLine]) -> [DiffRow] {
        var near = Set<Int>()
        for (index, line) in lines.enumerated() where line.kind != .same { near.formUnion(index - 2...index + 2) }
        var (result, skipped) = ([DiffRow](), 0)
        for (index, line) in lines.enumerated() {
            if near.contains(index) {
                if skipped > 0 { result.append(.gap(skipped)); skipped = 0 }
                result.append(.line(line))
            } else {
                skipped += 1
            }
        }
        return skipped > 0 && !result.isEmpty ? result + [.gap(skipped)] : result
    }
}

extension NoteSummary {
    /// Also for a tag below the wanted one.
    func has(tag wanted: String) -> Bool {
        let wanted = wanted.lowercased()
        return tags.contains { $0.lowercased() == wanted || $0.lowercased().hasPrefix(wanted + "/") }
    }

    /// The hour today, the date before that.
    var changed: String {
        let date = Date(timeIntervalSince1970: Double(modifiedMs) / 1000)
        if Calendar.current.isDateInToday(date) { return date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Language.current.locale)) }
        if Calendar.current.isDateInYesterday(date) { return tr("yesterday") }
        return date.formatted(.dateTime.day().month(.abbreviated).locale(Language.current.locale))
    }
}

extension Version {
    private var date: Date { Date(timeIntervalSince1970: Double(savedAtMs) / 1000) }
    var day: Date { Calendar.current.startOfDay(for: date) }
    var hour: String { date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Language.current.locale)) }
    var when: String { date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Language.current.locale)) }
}

extension VersionReason {
    var name: String {
        switch self {
        case .edit: tr("edit")
        case .outsideChange: tr("change from outside the app")
        case .beforeMerge: tr("before a merge")
        case .beforeRestore: tr("before a restore")
        case .unsaved: tr("not saved because of a conflict")
        }
    }
}

import Foundation

/// Days as ISO text in the user's time zone, the form used in notes and by the core.
nonisolated enum Day {
    private static let calendar = Calendar(identifier: .gregorian)

    static func iso(_ date: Date = .now, adding days: Int = 0) -> String {
        let day = calendar.dateComponents([.year, .month, .day], from: calendar.date(byAdding: .day, value: days, to: date) ?? date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    static func nextMonday(after date: Date = .now) -> String {
        iso(calendar.nextDate(after: date, matching: DateComponents(weekday: 2), matchingPolicy: .nextTime) ?? date)
    }

    static func date(_ iso: String?) -> Date {
        let parts = (iso ?? "").split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return .now }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) ?? .now
    }
}

nonisolated extension TimeInterval {
    /// "0:07" or "1:02:03", as transcripts write it.
    var clock: String {
        let whole = Int(max(self, 0))
        let (hours, minutes, seconds) = (whole / 3600, whole / 60 % 60, String(format: "%02d", whole % 60))
        return hours > 0 ? "\(hours):\(String(format: "%02d", minutes)):\(seconds)" : "\(minutes):\(seconds)"
    }
}

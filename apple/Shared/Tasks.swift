import Foundation
import NoterCore
import Observation

/// Days as ISO text in the user's time zone, the form used in notes and by the core.
enum Day {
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

    /// "today 15:00", "Friday" or "12 Jan".
    static func label(_ iso: String, time: String? = nil) -> String {
        let parts = iso.split(separator: "-").map(String.init)
        guard parts.count == 3 else { return iso }
        return MarkdownStyle.dateLabel(year: parts[0], month: parts[1], day: parts[2], time: time) ?? iso
    }
}

extension QuickTask {
    /// Words that say no day or hour take the given ones. Nil without any text.
    static func read(_ text: String, today: String, day: String? = nil, time: String? = nil) -> Self? {
        guard let phrase = (try? readQuickPhrase(input: text, today: today)) ?? nil else { return nil }
        return Self(text: phrase.text, due: phrase.due ?? day ?? today, time: phrase.time ?? (phrase.due == nil ? time : nil))
    }
}

/// Rows of Today, including finished ones that have not left yet.
@Observable
final class TodayTasks {
    struct Row: Identifiable {
        let id: String
        let item: DatedTask
        /// Set when the task was just completed here.
        let finished: UUID?
    }

    struct Notice: Equatable {
        let id: UUID
        let text: String
    }

    private struct Leaving {
        let id: UUID
        let item: DatedTask
    }

    private let model: NotesModel
    private let pause: Duration
    private var leaving: [Leaving] = []
    /// Missing while the file is being changed.
    private var changes: [UUID: TaskChange] = [:]
    var notice: Notice?
    /// Open tasks until a later day than the model keeps.
    private var later: [DatedTask]?
    @ObservationIgnored private var until: String?
    @ObservationIgnored private var queue: Task<Void, Never>?

    init(model: NotesModel, pause: Duration = .seconds(1.4)) { (self.model, self.pause) = (model, pause) }

    private var tasks: [DatedTask] { later ?? model.tasks }

    /// The model keeps late tasks and those of the next seven days. Later days are read when they are shown.
    func show(until day: String) async {
        until = day > Day.iso(adding: 7) ? day : nil
        await load()
    }

    private func load() async {
        guard let until else { return later = nil }
        let found = await model.attempt { try $0.datedTasks(until: until) }
        if let found, self.until == until { later = found }
    }

    var rows: [Row] {
        var open = tasks
        for row in leaving where changes[row.id] == nil {
            if let at = Self.index(of: row.item, in: open) { open.remove(at: at) }
        }
        let all = open.map { (item: $0, finished: UUID?.none) } + leaving.map { ($0.item, $0.id) }
        var seen: [String: Int] = [:]
        return all.sorted { Self.order($0.item) < Self.order($1.item) }.map { item, finished in
            // Not the line number: it moves when a task above repeats.
            let name = "\(item.path)|\(item.task.source)"
            seen[name, default: 0] += 1
            return Row(id: "\(name)|\(seen[name, default: 0])", item: item, finished: finished)
        }
    }

    /// The order of the core, for putting finished rows back where they were.
    private static func order(_ item: DatedTask) -> (String, String, String, UInt32) {
        (item.task.due ?? "", item.task.time ?? "~", item.path, item.task.line)
    }

    private static func index(of item: DatedTask, in tasks: [DatedTask]) -> Int? {
        tasks.firstIndex(of: item) ?? tasks.firstIndex { $0.path == item.path && $0.task.source == item.task.source }
    }

    func toggle(_ row: Row) {
        if let finished = row.finished { undo(finished) } else { complete(row.item) }
    }

    func complete(_ item: DatedTask) {
        let id = UUID()
        leaving.append(Leaving(id: id, item: item))
        enqueue { [self] in
            guard let change = await model.complete(current(item)) else { return leaving.removeAll { $0.id == id } }
            record(change, as: id, text: tr("Completed: \(item.task.text)"))
            await load()
            Task {
                try? await Task.sleep(for: pause)
                leaving.removeAll { $0.id == id }
            }
        }
    }

    func move(_ item: DatedTask, to due: String) {
        enqueue { [self] in
            guard let change = await model.move(current(item), to: due) else { return }
            record(change, as: UUID(), text: "\(item.task.text) · \(Day.label(due))")
            await load()
        }
    }

    func undo(_ id: UUID) {
        enqueue { [self] in
            guard let change = changes.removeValue(forKey: id) else { return }
            if await model.undo(change) { shift(below: change, by: -Int(change.addedLines)) }
            await load()
            leaving.removeAll { $0.id == id }
            if notice?.id == id { notice = nil }
        }
    }

    /// Several quick clicks change one note after another, and each needs the line numbers left by the previous one.
    private func enqueue(_ work: @escaping () async -> Void) {
        let previous = queue
        queue = Task {
            await previous?.value
            await work()
        }
    }

    func settle() async { await queue?.value }

    private func current(_ item: DatedTask) -> DatedTask {
        Self.index(of: item, in: tasks).map { tasks[$0] } ?? item
    }

    private func record(_ change: TaskChange, as id: UUID, text: String) {
        shift(below: change, by: Int(change.addedLines))
        changes[id] = change
        notice = Notice(id: id, text: text)
    }

    private func shift(below change: TaskChange, by lines: Int) {
        guard lines != 0 else { return }
        for (id, other) in changes where other.path == change.path && other.line > change.line {
            changes[id]?.line = UInt32(Int(other.line) + lines)
        }
    }
}

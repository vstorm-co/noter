import NoterCore
import Observation
import UserNotifications

struct Reminder: Equatable, Sendable {
    let id: String
    let title: String
    let note: String
    /// Without a time zone, so 15:00 stays 15:00 after a journey.
    let date: DateComponents
}

/// What Noter needs from the notification centre of the system.
protocol ReminderCenter {
    /// Asks the user only when `asking` and only the first time.
    func isAllowed(asking: Bool) async throws -> Bool
    /// Afterwards exactly these reminders are waiting.
    func replace(with reminders: [Reminder]) async throws
}

/// Local notifications for open tasks with a date and a time.
@Observable
final class Reminders {
    enum Problem: Equatable { case denied, failed(String) }

    /// The system keeps no more than this many waiting.
    private static let limit = 64
    private static let key = "taskReminders"

    private(set) var isOn: Bool
    /// For the editor, which has no model.
    static var areOn: Bool { UserDefaults.standard.bool(forKey: key) }
    private(set) var problem: Problem?
    @ObservationIgnored private let center: any ReminderCenter
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var wanted: [Reminder]?
    @ObservationIgnored private var scheduled: [Reminder]?
    @ObservationIgnored private var applying = false

    init(center: any ReminderCenter, defaults: UserDefaults = .standard) {
        (self.center, self.defaults) = (center, defaults)
        isOn = defaults.bool(forKey: Self.key)
    }

    /// The switch stays on without permission, so that allowing notifications later is enough.
    func turn(on: Bool) async {
        isOn = on
        defaults.set(on, forKey: Self.key)
        problem = nil
        if on {
            do { if try await !center.isAllowed(asking: true) { problem = .denied } } catch { problem = .failed(error.localizedDescription) }
        } else {
            await apply([])
        }
    }

    func update(_ tasks: [DatedTask], now: Date = .now) async {
        guard isOn else { return }
        await apply(Self.reminders(for: tasks, after: now))
    }

    /// Expects tasks in the order of their dates.
    static func reminders(for tasks: [DatedTask], after now: Date) -> [Reminder] {
        let all = tasks.compactMap { item -> Reminder? in
            guard let due = item.task.due, let time = item.task.time else { return nil }
            let (day, clock) = (due.split(separator: "-").compactMap { Int($0) }, time.split(separator: ":").compactMap { Int($0) })
            guard day.count == 3, clock.count == 2 else { return nil }
            let date = DateComponents(year: day[0], month: day[1], day: day[2], hour: clock[0], minute: clock[1])
            guard let moment = Calendar(identifier: .gregorian).date(from: date), moment > now else { return nil }
            return Reminder(id: "task|\(item.path)|\(item.task.source)", title: item.task.text, note: item.title, date: date)
        }
        return Array(all.prefix(limit))
    }

    /// Lists reload after every save, so an unchanged set costs nothing, and only the newest set is applied.
    private func apply(_ reminders: [Reminder]) async {
        wanted = reminders
        guard !applying else { return }
        applying = true
        defer { applying = false }
        while let next = wanted {
            wanted = nil
            guard next != scheduled || problem != nil else { continue }
            do {
                if isOn, try await !center.isAllowed(asking: false) {
                    (scheduled, problem) = (nil, .denied)
                    continue
                }
                try await center.replace(with: next)
                (scheduled, problem) = (next, nil)
            } catch {
                (scheduled, problem) = (nil, .failed(error.localizedDescription))
            }
        }
    }
}

/// The system calls the delegate on its own queue, so nothing here belongs to the main actor.
nonisolated final class SystemReminderCenter: NSObject, ReminderCenter, UNUserNotificationCenterDelegate {
    private static let prefix = "task|"

    func isAllowed(asking: Bool) async throws -> Bool {
        let center = UNUserNotificationCenter.current()
        // Without a delegate the system stays silent while Noter is in front.
        center.delegate = self
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional: return true
        case .notDetermined where asking:
            do { return try await center.requestAuthorization(options: [.alert, .sound]) }
            catch let error as UNError where error.code == .notificationsNotAllowed { return false }
        default: return false
        }
    }

    func replace(with reminders: [Reminder]) async throws {
        let center = UNUserNotificationCenter.current()
        let kept = Set(reminders.map(\.id))
        let waiting = await center.pendingNotificationRequests().map(\.identifier)
        center.removePendingNotificationRequests(withIdentifiers: waiting.filter { $0.hasPrefix(Self.prefix) && !kept.contains($0) })
        for reminder in reminders {
            let content = UNMutableNotificationContent()
            (content.title, content.body, content.sound) = (reminder.title, reminder.note, .default)
            let trigger = UNCalendarNotificationTrigger(dateMatching: reminder.date, repeats: false)
            try await center.add(UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger))
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}

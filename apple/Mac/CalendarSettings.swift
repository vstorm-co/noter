import SwiftUI

/// Accounts and calendars. macOS keeps the accounts, so one sign-in serves every app and Noter never sees a password.
struct CalendarSettings: View {
    let events: Events

    var body: some View {
        Card(title: tr("Events"), note: tr("Noter only reads events. It never changes or sends them.")) {
            SwitchRow(title: tr("Show events from my calendars"), detail: tr("In Today and in the calendar, next to tasks"),
                      isOn: Binding(get: { events.isOn }, set: { on in Task { await events.turn(on: on) } }))
            if events.isOn, events.denied { EventsProblem().settingRow() }
        }
        Card(title: tr("Accounts"), note: tr("macOS opens Internet Accounts. Choose the service, sign in and turn on Calendars. The events then appear here by themselves; the first time can take a few minutes.")) {
            ForEach(CalendarService.allCases) { service in
                SettingRow(title: service.name, detail: service.hint) {
                    Button(tr("Connect…")) { connect() }.buttonStyle(MainButton(quiet: true)).fixedSize().accessibilityLabel(tr("Connect \(service.name)"))
                }
            }
        }
        ForEach(accounts, id: \.name) { account in
            Card(title: account.name) {
                ForEach(account.calendars) { calendar in
                    SwitchRow(title: calendar.title, isOn: Binding(get: { !events.hidden.contains(calendar.id) }, set: { events.show(calendar, $0) }))
                }
            }
        }
        Color.clear.frame(height: 0).task { events.refresh() }
            // The user comes back from System Settings with a new account.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in if events.isOn { events.refresh() } }
    }

    private var accounts: [(name: String, calendars: [EventCalendar])] {
        Dictionary(grouping: events.calendars, by: \.account).map { ($0.key, $0.value) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func connect() {
        Task {
            // Permission is asked here, while it is clear what it is for.
            if !events.isOn { await events.turn(on: true) }
            if let url = URL(string: "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension") { NSWorkspace.shared.open(url) }
        }
    }
}

private enum CalendarService: String, CaseIterable, Identifiable {
    case google, apple, microsoft, other

    var id: String { rawValue }
    var name: String {
        switch self {
        case .google: "Google"
        case .apple: "Apple (iCloud)"
        case .microsoft: "Microsoft 365, Outlook"
        case .other: tr("Other (CalDAV)")
        }
    }

    var hint: String {
        switch self {
        case .google: tr("Google Calendar, also of a company")
        case .apple: tr("Usually signed in already")
        case .microsoft: tr("Choose Microsoft Exchange in the list")
        case .other: tr("Fastmail, Nextcloud and others: Add Other Account › CalDAV")
        }
    }
}

import NoterCore
import SwiftUI

struct SettingsScreen: View {
    @Bindable var model: PhoneModel
    @AppStorage(Language.key) private var language = Language.en.rawValue
    @AppStorage(Preference.appearance) private var appearance = "system"
    @AppStorage(Preference.textSize) private var textSize = PhoneText.standard
    @AppStorage(Preference.standardProperties) private var standard = true
    @AppStorage(Preference.dateWords) private var dateWords = true
    private let text = TextStyleSetting()
    @State private var choosing = false
    @State private var showsNotices = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(tr("Language"), selection: $language) { ForEach(Language.allCases) { Text($0.name).tag($0.rawValue) } }
                        .onChange(of: language) { Language.current.apply() }
                    Picker(tr("Theme"), selection: $appearance) {
                        Text(tr("Same as system")).tag("system")
                        Text(tr("Light")).tag("light")
                        Text(tr("Dark")).tag("dark")
                    }
                } footer: { Text(tr("System menus change after Noter is opened again.")) }
                Section {
                    Picker(tr("Text size"), selection: $textSize) { ForEach(PhoneText.sizes, id: \.self) { Text("\(Int($0))").tag($0) } }.pickerStyle(.segmented)
                    Text(tr("A note looks like this.")).font(Font(text.face.font(PhoneText.scale(textSize, typeSize) * MarkdownStyle.size))).padding(.vertical, 6)
                    Picker(tr("Font"), selection: text.$face) { ForEach(TextFace.allCases) { Text($0.name).tag($0) } }
                    Picker(tr("Headings"), selection: text.$headings) {
                        Text(tr("Small")).tag(0.85)
                        Text(tr("Normal")).tag(1.0)
                        Text(tr("Large")).tag(1.25)
                    }
                    Picker(tr("Line spacing"), selection: text.$lines) {
                        Text(tr("Tight")).tag(0.88)
                        Text(tr("Normal")).tag(1.0)
                        Text(tr("Loose")).tag(1.18)
                    }
                    Picker(tr("Space between paragraphs"), selection: text.$paragraphs) {
                        Text(tr("Small")).tag(0.55)
                        Text(tr("Normal")).tag(1.0)
                        Text(tr("Large")).tag(1.7)
                    }
                } header: { Text(tr("Text")) } footer: { Text(tr("It also follows the text size of the iPhone.")) }
                Section {
                    Toggle(isOn: text.$showsSigns) {
                        Text(tr("Always show Markdown signs"))
                        Text(tr("Otherwise only in the paragraph with the cursor"))
                    }
                    Toggle(isOn: $dateWords) {
                        Text(tr("Words into dates"))
                        Text(tr("Turns @today, @tomorrow or @friday into the date"))
                    }
                } header: { Text(tr("Writing")) }
                Section {
                    Toggle(tr("Remind me about tasks with a time"), isOn: Binding(get: { model.reminders.isOn }, set: { on in
                        Task {
                            await model.reminders.turn(on: on)
                            await model.updateReminders()
                        }
                    }))
                    if let problem = model.reminders.problem { ReminderProblem(problem: problem) }
                } header: { Text(tr("Reminders")) }
                Section {
                    Toggle(tr("Show events from my calendars"), isOn: Binding(get: { model.events.isOn }, set: { on in Task { await model.events.turn(on: on) } }))
                    if model.events.isOn {
                        if model.events.denied { CalendarProblem() }
                        ForEach(model.events.calendars) { calendar in
                            Toggle(isOn: Binding(get: { !model.events.hidden.contains(calendar.id) }, set: { model.events.show(calendar, $0) })) {
                                Text(calendar.title)
                                Text(calendar.account)
                            }
                        }
                    }
                } header: { Text(tr("Calendar")) } footer: { Text(tr("Events are shown in Today. Noter only reads them.")) }
                Section {
                    Button { model.showsRecordingSettings = true } label: {
                        LabeledContent {
                            HStack(spacing: 6) {
                                Text(model.speech.service.name)
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(\.ring)).accessibilityHidden(true)
                            }
                        } label: { Text(tr("Transcription and summaries")) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } header: { Text(tr("Recording")) } footer: { Text(tr("Recordings of the microphone go into your notes. iOS does not let any app record phone calls.")) }
                Section {
                    Toggle(isOn: $standard) {
                        Text(tr("Standard properties"))
                        Text(tr("Adds created, updated and tags. The updated date then follows your edits."))
                    }
                } header: { Text(tr("New notes")) }
                Section {
                    LabeledContent(tr("Notes folder"), value: model.store.name)
                    if model.store.place != .cloud { Button(tr("Use iCloud Drive")) { Task { await model.openCloud() } } }
                    if model.store.place != .phone { Button(tr("Use this iPhone only")) { Task { await model.createFolder() } } }
                    Button(tr("Choose another folder…")) { choosing = true }
                } footer: {
                    Text(model.store.place == .phone ? tr("The notes are on this iPhone, in the Files app under Noter. Changing the folder does not move them.") : tr("The app that owns this folder, for example iCloud Drive, keeps it the same on your devices. The history of versions stays on this iPhone."))
                }
                Section {
                    NavigationLink { EncryptedSyncScreen(model: model) } label: { LabeledContent(tr("Encrypted sync"), value: model.encrypted.isOn ? tr("On") : tr("Off")) }
                }
                Section {
                    LabeledContent(tr("Version"), value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    Button(tr("Licences")) { showsNotices = true }
                }
            }
            .scrollContentBackground(.hidden).background(Color(\.panel))
            .navigationTitle(tr("Settings")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("Close")) { dismiss() } } }
            .navigationDestination(isPresented: $showsNotices) { Notices() }
            .navigationDestination(isPresented: $model.showsRecordingSettings) { RecordingSettings(model: model) }
            .folderPicker(isPresented: $choosing, model: model)
        }
        .foregroundStyle(Color(\.text)).tint(Color(\.accent)).preferredColorScheme(Preference.colorScheme(appearance))
        .task { model.events.refresh() }
    }
}

private struct Notices: View {
    var body: some View {
        ScrollView {
            Text(Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "")
                .font(.footnote.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
        .background(Color(\.content)).navigationTitle(tr("Licences")).navigationBarTitleDisplayMode(.inline)
    }
}

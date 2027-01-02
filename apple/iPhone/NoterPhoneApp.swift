import AppIntents
import QuickLook
import SwiftUI

@main
struct NoterPhoneApp: App {
    @State private var model: PhoneModel
    private let activity: RecordingActivity

    init() {
        let model = PhoneModel(group: .shared)
        self.model = model
        // A shortcut may start the app without a screen.
        let notes: NotesModel = model
        AppDependencyManager.shared.add(dependency: notes)
        AppDependencyManager.shared.add(dependency: AppActions(start: { await model.start($0) }, record: { await model.control($0) }))
        activity = RecordingActivity(recorder: model.recorder, display: SystemRecordingDisplay())
    }

    var body: some Scene {
        WindowGroup { RootView(model: model) }
    }
}

struct RootView: View {
    @Bindable var model: PhoneModel
    @AppStorage(Preference.appearance) private var appearance = "system"
    @AppStorage(Language.key) private var language = Language.en.rawValue
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch model.phase {
            case .starting: Color(\.content).ignoresSafeArea()
            case .welcome: FirstRun(model: model)
            case .ready: MainTabs(model: model)
            }
        }
        // Every text is read again in the new language.
        .id(language)
        .tint(Color(\.accent)).foregroundStyle(Color(\.text))
        .environment(\.locale, Language.current.locale)
        .preferredColorScheme(Preference.colorScheme(appearance))
        .quickLookPreview($model.preview)
        .task { await model.prepare() }
        .onOpenURL { url in if url == TodayLink.url { model.tab = .today } else { Task { await model.open(address: url.absoluteString) } } }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: Task { await model.pause() }
            case .active: Task { await model.resume() }
            default: break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in Task { await model.refresh() } }
    }
}

struct MainTabs: View {
    @Bindable var model: PhoneModel

    var body: some View {
        TabView(selection: $model.tab) {
            Tab(tr("Today"), systemImage: "checkmark.circle", value: PhoneModel.Tab.today) { stack($model.today) { TodayScreen(model: model) } }
            Tab(tr("Calendar"), systemImage: "calendar", value: PhoneModel.Tab.calendar) { stack($model.calendar) { CalendarScreen(model: model) } }
            Tab(tr("Notes"), systemImage: "doc.text", value: PhoneModel.Tab.notes) { stack($model.library) { NotesScreen(model: model) } }
            Tab(tr("Boards"), systemImage: "rectangle.split.3x1", value: PhoneModel.Tab.boards) { stack($model.boardScreens) { BoardsScreen(model: model) } }
        }
        .sheet(isPresented: $model.showsSettings) { SettingsScreen(model: model) }
        .sheet(isPresented: $model.addsTask) { NewTaskSheet(model: model, entry: .init(day: .now), today: Day.iso()) }
        .recordingReminder(model)
        .animation(.smooth(duration: 0.25), value: model.message)
    }

    /// Keeps a message off the button for a new note.
    private let aboveNewNote: CGFloat = 76
    private var undo: (name: String, run: () -> Void)? { model.undo == nil ? nil : (name: tr("Undo"), run: { model.takeBack() }) }

    private func stack(_ screens: Binding<[PhoneModel.Screen]>, @ViewBuilder root: () -> some View) -> some View {
        NavigationStack(path: screens) {
            root().navigationDestination(for: PhoneModel.Screen.self) { screen in
                switch screen {
                case .note(let place): NoteScreen(model: model, place: place)
                case .board(let place): BoardScreen(model: model, place: place)
                case .all: NoteList(model: model, title: tr("All Notes"), notes: model.allNotes)
                case .folder(let folder): NoteList(model: model, title: PhoneModel.title(of: folder), notes: model.notes.filter { !$0.board && $0.path.hasPrefix(folder + "/") })
                case .tag(let tag): NoteList(model: model, title: "#" + tag, notes: model.notes(tagged: tag))
                case .trash: TrashScreen(model: model)
                case .graph(let place): GraphScreen(model: model, around: place)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let message = model.message { Notice(text: message, action: undo) { model.message = nil }.padding(.bottom, aboveNewNote) }
                RecordingBar(model: model)
            }
        }
    }
}

struct SettingsButton: ToolbarContent {
    let model: PhoneModel
    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) { Button(tr("Settings"), systemImage: "gearshape") { model.showsSettings = true } }
    }
}

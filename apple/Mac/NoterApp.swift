import AppIntents
import SwiftUI

@main
struct NoterApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @AppStorage(Preference.appearance) private var appearance = "system"
    @AppStorage(Language.key) private var language = Language.en.rawValue

    init() { Language.current.apply() }

    var body: some Scene {
        Window("Noter", id: "main") {
            MainView(model: delegate.model)
                .environment(delegate.capture)
                .id(language)
                .environment(\.locale, Language.current.locale)
                // On the app and not on this window, so that menus and the capture window follow it too.
                .onChange(of: appearance, initial: true) {
                    NSApp.appearance = switch Preference.colorScheme(appearance) {
                    case .light: NSAppearance(named: .aqua)
                    case .dark: NSAppearance(named: .darkAqua)
                    default: nil
                    }
                }
                .task { await delegate.model.prepare() }
                .onOpenURL { url in Task { await delegate.model.open(address: url.absoluteString) } }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1320, height: 860)
        .commands { NoterCommands(model: delegate.model, capture: delegate.capture, language: language) }

        // A meeting is usually in another app, so a recording always shows next to the clock.
        MenuBarExtra(isInserted: Binding(get: { delegate.capture.isOn || delegate.model.recorder.isActive }, set: { if !delegate.model.recorder.isActive { delegate.capture.turn(on: $0) } })) {
            StatusMenu(model: delegate.model, capture: delegate.capture).id(language)
        } label: {
            if delegate.model.recorder.isActive {
                Image(systemName: "record.circle.fill").accessibilityLabel(tr("Recording"))
            } else {
                Image(systemName: "square.and.pencil").accessibilityLabel("Noter")
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private(set) lazy var capture = QuickCapture(model: model)

    func applicationWillFinishLaunching(_ notification: Notification) {
        // A shortcut may start the app without its window.
        let notes: NotesModel = model
        AppDependencyManager.shared.add(dependency: notes)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Tests run inside the app and must not take keys from the user.
        if NSClassFromString("XCTestCase") == nil { capture.start() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !capture.isOn && !model.recorder.isActive }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // A card or title still being typed is kept when its field loses focus, which SwiftUI reports a moment later.
        sender.windows.forEach { $0.makeFirstResponder(nil) }
        RunLoop.main.run(until: .now + 0.05)
        guard model.isFinishingRecording || [.recording, .paused].contains(model.recorder.state) else { return quit() }
        Task {
            await model.finishRecording(transcribing: false)
            sender.reply(toApplicationShouldTerminate: quit() == .terminateNow)
        }
        return .terminateLater
    }

    private func quit() -> NSApplication.TerminateReply {
        if model.saveBeforeQuitting() {
            model.terminals.forEach { $0.stop() }
            return .terminateNow
        }
        return .terminateCancel
    }

    func applicationDidResignActive(_ notification: Notification) { Task { await model.saveNow() } }
}

private struct NoterCommands: Commands {
    let model: AppModel
    let capture: QuickCapture
    /// Only to build the menus again after a change.
    let language: String

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button(tr("Settings…")) { model.openSettings() }.keyboardShortcut(",").disabled(model.vault == nil)
        }
        CommandGroup(replacing: .newItem) {
            Button(tr("New Note")) { Task { await model.create() } }.keyboardShortcut("n")
            Menu(tr("New from Template")) {
                ForEach(model.templates, id: \.path) { template in
                    Button(template.title) { Task { await model.create(title: template.title, template: template.path) } }
                }
            }
            .disabled(model.templates.isEmpty)
            // Its keys work in every app, so the menu only names them.
            Button(tr("Quick capture") + (capture.isOn ? "   \(capture.shortcut.name)" : "")) { capture.open() }
            Button(model.recorder.isActive ? tr("Stop recording") : tr("Record a meeting")) { Task { await model.recorder.isActive ? model.finishRecording() : model.record() } }
                .keyboardShortcut("r", modifiers: [.command, .shift]).disabled(model.vault == nil)
            Button(model.playback.isPlaying ? tr("Pause playback") : tr("Continue playback")) { model.togglePlayback() }
                .keyboardShortcut("p", modifiers: [.command, .option]).disabled(model.playback.recording == nil)
            Divider()
            Button(tr("Add Files…")) { model.chooseFiles(for: model.currentFolder) }.keyboardShortcut("a", modifiers: [.command, .shift]).disabled(model.vault == nil)
            Button(tr("Open Folder…")) { Task { await model.chooseVault() } }.keyboardShortcut("o")
        }
        CommandGroup(replacing: .saveItem) {
            Button(tr("Save")) { Task { await model.saveNow() } }.keyboardShortcut("s")
            Button(tr("Sync")) { Task { await model.syncEverything() } }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(!model.syncs)
        }
        CommandGroup(after: .saveItem) {
            if let path = model.document?.path { ExportMenu(model: model, path: path) }
        }
        CommandGroup(replacing: .printItem) {
            Button(tr("Print…")) { Task { await model.printNote() } }.keyboardShortcut("p").disabled(model.document == nil)
        }
        CommandGroup(after: .textEditing) {
            Button(tr("Search notes and commands")) { model.paletteOpen.toggle() }.keyboardShortcut("k")
        }
        CommandGroup(replacing: .textFormatting) {
            Button(tr("Bold")) { model.editor.wrap("**") }.keyboardShortcut("b")
            Button(tr("Italic")) { model.editor.wrap("*") }.keyboardShortcut("i")
            Button(tr("Add property")) { model.addingProperty = true }.keyboardShortcut(";").disabled(model.document == nil)
            Button(tr("Checkbox")) { model.editor.toggleCheckbox() }.keyboardShortcut("l")
        }
        CommandGroup(before: .sidebar) {
            Button(tr("Show or hide the sidebar")) {
                let shown = UserDefaults.standard.object(forKey: Preference.sidebarShown) as? Bool ?? true
                UserDefaults.standard.set(!shown, forKey: Preference.sidebarShown)
            }
            .keyboardShortcut("s", modifiers: [.command, .control]).disabled(model.vault == nil)
            Button(SidebarPart.calendar.name) { model.place = .calendar }.keyboardShortcut("k", modifiers: [.command, .control]).disabled(model.vault == nil)
            Button(SidebarPart.graph.name) { model.place = .graph }.keyboardShortcut("g", modifiers: [.command, .control]).disabled(model.vault == nil)
            Button(tr("Outline")) { model.panel = model.panel == .outline ? nil : .outline }
                .keyboardShortcut("o", modifiers: [.command, .shift]).disabled(!model.showsNote)
            Button(tr("Fold or unfold the section")) { model.editor.toggleFold() }.keyboardShortcut("[", modifiers: [.command, .option]).disabled(model.document == nil)
            Button(tr("Fold all sections")) { model.editor.foldAll() }.disabled(model.document == nil)
            Button(tr("Unfold all sections")) { model.editor.unfoldAll() }.keyboardShortcut("]", modifiers: [.command, .option]).disabled(model.document == nil)
            Button(tr("Version history")) { model.panel = model.panel == .history ? nil : .history }
                .keyboardShortcut("h", modifiers: [.command, .shift]).disabled(!model.showsVersions)
            Button("Terminal") { Task { await model.openTerminalPanel() } }
                .keyboardShortcut("t", modifiers: [.command, .shift])
        }
    }
}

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
                .id(language)
                .environment(\.locale, Language.current.locale)
                .preferredColorScheme(Preference.colorScheme(appearance))
                .task { await delegate.model.openLastVault() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1320, height: 860)
        .commands { NoterCommands(model: delegate.model, language: language) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // A card or title still being typed is kept when its field loses focus, which SwiftUI reports a moment later.
        sender.windows.forEach { $0.makeFirstResponder(nil) }
        RunLoop.main.run(until: .now + 0.05)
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
            Divider()
            Button(tr("Open Folder…")) { Task { await model.chooseVault() } }.keyboardShortcut("o")
        }
        CommandGroup(replacing: .saveItem) {
            Button(tr("Save")) { Task { await model.saveNow() } }.keyboardShortcut("s")
            Button(tr("Sync")) { Task { await model.sync() } }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(model.git?.connected != true)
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
            Button(SidebarPart.graph.name) { model.place = .graph }.keyboardShortcut("g", modifiers: [.command, .control]).disabled(model.vault == nil)
            Button(tr("Version history")) { model.panel = model.panel == .history ? nil : .history }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Button("Terminal") { Task { await model.openTerminalPanel() } }
                .keyboardShortcut("t", modifiers: [.command, .shift])
        }
    }
}

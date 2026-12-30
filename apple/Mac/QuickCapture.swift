import AppKit
import Carbon.HIToolbox
import NoterCore
import SwiftUI

/// Keys that open the capture window from any app.
struct Shortcut: Equatable, Codable {
    var key: UInt32
    /// In the form of the system function that registers it.
    var modifiers: UInt32
    var name: String

    static let standard = Self(key: UInt32(kVK_ANSI_N), modifiers: UInt32(controlKey | optionKey), name: "⌃⌥N")

    init(key: UInt32, modifiers: UInt32, name: String) { (self.key, self.modifiers, self.name) = (key, modifiers, name) }

    /// Nil for a plain letter: it could not be typed anywhere any more.
    init?(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard !flags.isDisjoint(with: [.command, .control]) || flags == [.option, .shift] else { return nil }
        let marks: [(NSEvent.ModifierFlags, Int, String)] = [(.control, controlKey, "⌃"), (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")]
        let used = marks.filter { flags.contains($0.0) }
        // The letter on the key, not the one the modifiers would write.
        let letter = event.keyCode == UInt16(kVK_Space) ? tr("Space") : (event.characters(byApplyingModifiers: []) ?? "").uppercased()
        guard !letter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self.init(key: UInt32(event.keyCode), modifiers: UInt32(used.reduce(0) { $0 | $1.1 }), name: used.map(\.2).joined() + letter)
    }
}

/// The global shortcut and its window.
@Observable
final class QuickCapture {
    private static let onKey = "quickCapture"
    private static let shortcutKey = "quickCaptureShortcut"

    private(set) var isOn: Bool
    private(set) var shortcut: Shortcut
    /// Another app has already taken these keys.
    private(set) var taken = false
    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var hotKey: EventHotKeyRef?
    @ObservationIgnored private var handler: EventHandlerRef?
    @ObservationIgnored private(set) var panel: NSPanel?

    init(model: AppModel, defaults: UserDefaults = .standard) {
        (self.model, self.defaults) = (model, defaults)
        isOn = defaults.object(forKey: Self.onKey) as? Bool ?? true
        shortcut = defaults.data(forKey: Self.shortcutKey).flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) } ?? .standard
    }

    func start() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return noErr }
            // Carbon calls this on the main thread.
            MainActor.assumeIsolated { Unmanaged<QuickCapture>.fromOpaque(context).takeUnretainedValue().toggle() }
            return noErr
        }, 1, &pressed, context, &handler)
        register()
    }

    func turn(on: Bool) {
        isOn = on
        defaults.set(on, forKey: Self.onKey)
        register()
    }

    func use(_ shortcut: Shortcut) {
        self.shortcut = shortcut
        defaults.set(try? JSONEncoder().encode(shortcut), forKey: Self.shortcutKey)
        register()
    }

    /// While new keys are being chosen, the old ones must not open the window.
    func pause() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
    }

    func register() {
        pause()
        taken = false
        guard isOn else { return }
        let id = EventHotKeyID(signature: 0x4E4F_5445, id: 1)
        taken = RegisterEventHotKey(shortcut.key, shortcut.modifiers, id, GetApplicationEventTarget(), 0, &hotKey) != noErr
    }

    // MARK: Window

    func toggle() { panel?.isVisible == true ? close() : open() }

    func open() {
        let panel = panel ?? makePanel()
        self.panel = panel
        if !panel.isVisible {
            panel.contentView = NSHostingView(rootView: CaptureView(model: model) { [weak self] in self?.close() }.environment(\.locale, Language.current.locale))
        }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: area.midX - CaptureView.width / 2 - CaptureView.margin, y: area.maxY - area.height * 0.22 + CaptureView.margin))
        }
        panel.makeKeyAndOrderFront(nil)
        // SwiftUI sets the focus only in the app in front, and this window opens over other apps.
        panel.contentView?.layoutSubtreeIfNeeded()
        if let field = panel.contentView.flatMap(Self.field) { panel.makeFirstResponder(field) }
    }

    private static func field(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap { field(in: $0) }.first
    }

    func close() { panel?.orderOut(nil) }

    private func makePanel() -> NSPanel {
        let panel = CapturePanel(contentRect: NSRect(x: 0, y: 0, width: CaptureView.width + 2 * CaptureView.margin, height: 200), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // The app in front stays in front and gets the keyboard back afterwards.
        (panel.level, panel.isFloatingPanel, panel.hidesOnDeactivate) = (.floating, true, false)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        (panel.isOpaque, panel.backgroundColor, panel.hasShadow) = (false, .clear, false)
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        return panel
    }
}

private final class CapturePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func resignKey() {
        super.resignKey()
        // Written words stay in the window until they are saved or discarded.
        orderOut(nil)
    }
}

/// What the typed text would become.
enum Capture: Equatable {
    case task(QuickTask), note(title: String, text: String)

    /// The first line names a note. A date in a single line makes it a task.
    static func read(_ text: String, asTask: Bool?, today: String) -> Self? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        if asTask != false, lines.count == 1 {
            let phrase = (try? readQuickPhrase(input: text, today: today)) ?? nil
            if asTask == true || phrase?.due != nil || phrase?.time != nil, let task = QuickTask.read(text, today: today) { return .task(task) }
        }
        let first = lines[0].trimmingCharacters(in: .whitespaces)
        // A long first sentence is text, and only its beginning is the name.
        let title = first.count <= 60 ? first : String(first.prefix(60).split(separator: " ").dropLast().joined(separator: " "))
        let name = title.isEmpty ? String(first.prefix(60)) : title
        let body = first.count <= 60 ? (lines.count > 1 ? lines[1].trimmingCharacters(in: .newlines) : "") : text
        return .note(title: name, text: body.isEmpty ? "" : body + "\n")
    }
}

struct CaptureView: View {
    static let width = 560.0
    /// Room for the shadow. The system would draw it around the square corners of the window.
    static let margin = 40.0

    let model: AppModel
    let onDone: () -> Void
    @AppStorage("captureDraft") private var text = ""
    @State private var asTask: Bool?
    @State private var saving = false
    @State private var failed = false

    var body: some View {
        let capture = Capture.read(text, asTask: asTask, today: Day.iso())
        VStack(alignment: .leading, spacing: 12) {
            TextField("", text: $text, prompt: Text(tr("Write a note, or a task with a date")).foregroundStyle(Color(\.secondary)), axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 18)).lineLimit(1...10)
                .accessibilityLabel(tr("Quick capture"))
                .onSubmit { save(capture) }
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.shift) else { return .ignored }
                    NSApp.sendAction(#selector(NSStandardKeyBindingResponding.insertNewlineIgnoringFieldEditor), to: nil, from: nil)
                    return .handled
                }
                .onExitCommand(perform: onDone)
            HStack(spacing: 12) {
                Choice(label: tr("Save as"), value: Binding(get: { if case .task = capture { true } else { asTask ?? false } }, set: { asTask = $0 }), options: [(false, tr("Note")), (true, tr("Task"))])
                Group {
                    if failed || model.vault == nil {
                        Text(model.vault == nil ? tr("Choose a notes folder in Noter first.") : model.message ?? tr("It could not be saved.")).foregroundStyle(.red)
                    } else if case .task(let task) = capture {
                        Text(Day.label(task.due, time: task.time)).foregroundStyle(Color(\.accent)).monospacedDigit()
                    } else {
                        Text(tr("⇧Return for a new line")).foregroundStyle(Color(\.secondary))
                    }
                }
                .font(.system(size: 13)).lineLimit(1)
                Spacer()
                Button(tr("Save")) { save(capture) }.buttonStyle(MainButton()).disabled(capture == nil || saving || model.vault == nil)
            }
        }
        .padding(18).frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .overWindows(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(Self.margin)
    }

    private func save(_ capture: Capture?) {
        guard let capture, !saving else { return }
        saving = true
        Task {
            let saved: Bool = switch capture {
            case .task(let task): await model.add(task)
            case .note(let title, let text): await model.newNote(in: "", title: title, text: text) != nil
            }
            (saving, failed) = (false, !saved)
            if saved {
                text = ""
                onDone()
            }
        }
    }
}

/// Waits for the next keys with a modifier.
struct ShortcutField: View {
    let capture: QuickCapture
    @State private var monitor: Any?

    var body: some View {
        Button(monitor == nil ? capture.shortcut.name : tr("Press new keys…")) { monitor == nil ? listen() : stop() }
            .buttonStyle(MainButton(quiet: true)).fixedSize().onDisappear { if monitor != nil { stop() } }
    }

    private func listen() {
        capture.pause()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) { stop() } else if let shortcut = Shortcut(event) {
                capture.use(shortcut)
                stop()
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        capture.register()
    }
}

/// The menu of the icon next to the clock.
struct StatusMenu: View {
    let model: AppModel
    let capture: QuickCapture
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let today = Day.iso()
        let tasks = model.tasks.filter { ($0.task.due ?? "~") <= today }
        if model.recorder.isActive {
            Button(tr("Stop recording")) { Task { await model.finishRecording() } }
            if let notice = model.recorder.notice { Text(notice.text) }
            Divider()
        }
        Button("\(tr("Quick capture"))   \(capture.shortcut.name)") { capture.open() }
        Divider()
        Section(tr("Today")) {
            if tasks.isEmpty { Text(tr("Nothing is due today")) }
            ForEach(tasks.prefix(8), id: \.self) { item in
                Button([item.task.time, item.task.text].compactMap(\.self).joined(separator: "  ")) {
                    show()
                    Task { await model.open(item) }
                }
            }
        }
        Divider()
        Button(tr("Open Noter")) { show() }
        Button(tr("Quit Noter")) { NSApp.terminate(nil) }
    }

    private func show() {
        openWindow(id: "main")
        NSApp.activate()
    }
}

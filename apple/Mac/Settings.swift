import NoterCore
import SwiftUI

/// Settings as a page of the main window, so a change shows at once in the app around it.
struct SettingsView: View {
    @Bindable var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Part: String, CaseIterable, Identifiable {
        case general, appearance, sidebar, editor, calendar, recording, intelligence, sync
        var id: String { rawValue }
        var name: String {
            switch self {
            case .general: tr("General")
            case .appearance: tr("Appearance")
            case .sidebar: tr("Sidebar")
            case .editor: tr("Editor")
            case .calendar: tr("Calendar")
            case .recording: tr("Recording")
            case .intelligence: tr("AI")
            case .sync: tr("Synchronization")
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text(tr("Settings")).font(.system(size: 30, weight: .bold)).tracking(-0.6)
                ViewThatFits(in: .horizontal) {
                    Choice(label: tr("Settings"), value: $model.settingsPart, options: Part.allCases.map { ($0, $0.name) }, wide: true)
                    Select(label: tr("Settings"), value: $model.settingsPart, options: Part.allCases.map { ($0, $0.name) })
                }
                ZStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 24) { page }.id(model.settingsPart).transition(.asymmetric(insertion: .opacity, removal: .identity))
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: model.settingsPart)
            }
            .frame(maxWidth: 660, alignment: .leading).padding(.horizontal, 44).padding(.top, 60).padding(.bottom, 60).frame(maxWidth: .infinity)
        }
        .tint(Color(\.accent))
        .background(PaneBackground(color: \.content, from: .window))
        .overlay(alignment: .topTrailing) {
            IconButton(symbol: "xmark", label: tr("Close settings")) { model.closeSettings() }
                .keyboardShortcut(.cancelAction).padding(3).floating().padding(.horizontal, 10).padding(.top, 6)
        }
    }

    @ViewBuilder private var page: some View {
        switch model.settingsPart {
        case .general: GeneralSettings(model: model)
        case .appearance: AppearanceSettings()
        case .sidebar: SidebarSettings()
        case .editor: EditorSettings()
        case .calendar: CalendarSettings(events: model.events)
        case .recording: RecordingSettings(model: model)
        case .intelligence: IntelligenceSettings(model: model)
        case .sync: SyncSettings(model: model)
        }
    }
}

// MARK: Building blocks

struct Card<Content: View>: View {
    var title: String?
    var note: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(\.secondary)).padding(.leading, 2) }
            VStack(spacing: 0) { content }
                .background(Color(\.block)).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            if let note { Text(note).font(.system(size: 12.5)).foregroundStyle(Color(\.secondary)).fixedSize(horizontal: false, vertical: true).padding(.leading, 2) }
        }
    }
}

struct SettingRow<Control: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14))
                if let detail { Text(detail).font(.system(size: 12.5)).foregroundStyle(Color(\.secondary)).lineLimit(2).truncationMode(.middle) }
            }
            Spacer(minLength: 0)
            control
        }
        .settingRow()
    }
}

struct SwitchRow: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool

    var body: some View {
        SettingRow(title: title, detail: detail) {
            Toggle(title, isOn: $isOn).toggleStyle(.switch).controlSize(.small).labelsHidden()
        }
    }
}

extension View {
    /// The line above the first row falls outside the card and is cut off.
    func settingRow() -> some View {
        padding(.horizontal, 16).padding(.vertical, 10).frame(minHeight: 54)
            .overlay(alignment: .top) { Color(\.line).frame(height: 1).offset(y: -1) }
    }
}

/// One of a list that can grow. `Choice` is for two or three that are worth seeing at once.
struct Select<Value: Hashable>: View {
    let label: String
    @Binding var value: Value
    let options: [(value: Value, name: String)]

    var body: some View {
        Menu {
            Picker(label, selection: $value) { ForEach(options, id: \.value) { Text($0.name).tag($0.value) } }.pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 8) {
                Text(options.first { $0.value == value }?.name ?? "").font(.system(size: 13, weight: .medium)).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Color(\.secondary))
            }
            .padding(.leading, 14).padding(.trailing, 11).frame(height: 32).background(Color(\.selection), in: Capsule()).contentShape(Capsule())
        }
        .menuStyle(.button).buttonStyle(.press).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(label).accessibilityValue(options.first { $0.value == value }?.name ?? "")
    }
}

/// Fills the width with the same room around every name. Equal columns would squeeze the long ones.
private struct EvenGaps: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let least = sizes.reduce(0) { $0 + $1.width }
        return CGSize(width: max(proposal.width ?? least, least), height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = subviews.map { $0.sizeThatFits(.unspecified).width }
        let extra = max(bounds.width - widths.reduce(0, +), 0) / CGFloat(max(subviews.count, 1))
        var x = bounds.minX
        for (view, width) in zip(subviews, widths) {
            view.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width + extra, height: bounds.height))
            x += width + extra
        }
    }
}

/// A few options side by side, with the chosen one sliding under the pointer.
struct Choice<Value: Hashable>: View {
    let label: String
    @Binding var value: Value
    let options: [(value: Value, name: String)]
    var wide = false
    @Namespace private var space
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let row = wide ? AnyLayout(EvenGaps()) : AnyLayout(HStackLayout(spacing: 2))
        row {
            ForEach(options, id: \.value) { option in
                let selected = option.value == value
                Button { value = option.value } label: {
                    Text(option.name).font(.system(size: 13, weight: selected ? .semibold : .regular)).lineLimit(1).fixedSize()
                        .foregroundStyle(Color(selected ? \.text : \.secondary))
                        .padding(.horizontal, wide ? 4 : 13).frame(maxWidth: wide ? .infinity : nil).frame(height: 28)
                        .background {
                            if selected {
                                Capsule().fill(Color(\.raised)).shadow(color: .black.opacity(0.12), radius: 2, y: 1).matchedGeometryEffect(id: "chosen", in: space)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.press).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3).background(Color(\.text).opacity(0.07), in: Capsule())
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: value)
        .fixedSize(horizontal: !wide, vertical: true)
        .accessibilityElement(children: .contain).accessibilityLabel(label)
    }
}

// MARK: General

private struct GeneralSettings: View {
    let model: AppModel
    @AppStorage(Language.key) private var language = Language.en.rawValue

    @Environment(QuickCapture.self) private var capture

    var body: some View {
        ProfileCard()
        Card(note: tr("System menus change after Noter is opened again.")) {
            SettingRow(title: tr("Language")) {
                Select(label: tr("Language"), value: $language, options: Language.allCases.map { ($0.rawValue, $0.name) })
                    .onChange(of: language) { Language.current.apply() }
            }
        }
        Card {
            SettingRow(title: tr("Notes folder"), detail: model.vault.map { ($0.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath }) {
                Button(tr("Change…")) { Task { await model.chooseVault() } }.buttonStyle(MainButton(quiet: true)).fixedSize()
            }
            SwitchRow(title: tr("Reminders"), detail: tr("Remind me about tasks with a time"), isOn: Binding(get: { model.reminders.isOn }, set: { on in
                Task {
                    await model.reminders.turn(on: on)
                    await model.updateReminders()
                }
            }))
            if let problem = model.reminders.problem { ReminderProblem(problem: problem).settingRow() }
        }
        CaptureCard(capture: capture)
        NewNotesCard(model: model)
        ImportCard(model: model)
    }
}

private struct CaptureCard: View {
    let capture: QuickCapture

    var body: some View {
        Card(title: tr("Quick capture"), note: tr("Noter then stays in the menu bar after its window is closed.")) {
            SwitchRow(title: tr("Capture from any app"), detail: tr("A small window for a note or a task, over whatever you are doing"),
                      isOn: Binding(get: { capture.isOn }, set: { capture.turn(on: $0) }))
            if capture.isOn {
                SettingRow(title: tr("Shortcut"), detail: capture.taken ? tr("Another app already uses these keys. Choose different ones.") : nil) { ShortcutField(capture: capture) }
            }
        }
    }
}

/// What every new note starts with.
private struct NewNotesCard: View {
    let model: AppModel
    @AppStorage(Preference.standardProperties) private var standard = true

    var body: some View {
        Card(title: tr("New notes"), note: tr("Right-click a folder in the sidebar to choose its template.")) {
            SwitchRow(title: tr("Standard properties"), detail: tr("Adds created, updated and tags. The updated date then follows your edits."), isOn: $standard)
            ForEach(model.folderTemplates, id: \.folder) { item in
                SettingRow(title: item.folder.isEmpty ? tr("All folders") : item.folder, detail: tr("Template: \(AppModel.title(of: item.template))")) {
                    Button(tr("Remove")) { Task { await model.setTemplate(nil, of: item.folder) } }.buttonStyle(MainButton(quiet: true))
                }
            }
        }
    }
}

/// Commands that connect agents to the notes. Noter does not change the settings of other tools itself.
struct AgentsCard: View {
    let model: AppModel
    @State private var readOnly = false
    @State private var copied: Tool?

    var body: some View {
        let agents = (model.tools ?? []).filter { $0.logo != nil }
        Group {
            if let vault = model.vault, !agents.isEmpty {
                Card(title: tr("AI agents"), note: tr("Run the command once in a terminal. The agent can then search, read and add to your notes from any folder. It cannot delete them, and Noter keeps earlier versions.")) {
                    SwitchRow(title: tr("Reading only"), detail: tr("The copied command lets the agent read, but not write"), isOn: $readOnly)
                    ForEach(agents) { tool in
                        SettingRow(title: tool.name) {
                            Button(copied == tool ? tr("Copied") : tr("Copy command")) { copy(tool, vault) }.buttonStyle(MainButton(quiet: true)).fixedSize()
                        }
                    }
                }
                .onChange(of: readOnly) { copied = nil }
            } else {
                Color.clear.frame(height: 0)
            }
        }
        .task { await model.findTools() }
    }

    private func copy(_ tool: Tool, _ vault: URL) {
        guard let command = tool.notesCommand(vault: vault, readOnly: readOnly) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        copied = tool
    }
}

private struct ProfileCard: View {
    @Bindable var profile = Profile.shared
    @State private var choosing = false
    @State private var targeted = false
    @State private var problem: String?

    var body: some View {
        Card(note: problem ?? tr("Your name and picture stay on this Mac.")) {
            HStack(spacing: 16) {
                Button { choosing = true } label: { AvatarView(size: 64, profile: profile) }
                    .buttonStyle(.press).help(tr("Choose Picture…")).accessibilityLabel(tr("Choose Picture…"))
                    .overlay { if targeted { Circle().stroke(Color(\.accent), lineWidth: 2) } }
                    .dropDestination(for: URL.self) { files, _ in
                        guard let file = files.first else { return false }
                        use(file)
                        return true
                    } isTargeted: { targeted = $0 }
                VStack(alignment: .leading, spacing: 10) {
                    TextField(tr("Name"), text: $profile.name, prompt: Text(NSFullUserName())).textFieldStyle(.plain).font(.system(size: 15, weight: .medium)).inputSurface()
                    HStack(spacing: 8) {
                        Button(tr("Choose Picture…")) { choosing = true }.buttonStyle(MainButton(quiet: true))
                        if profile.picture != nil { Button(tr("Remove Picture")) { attempt { try profile.removePicture() } }.buttonStyle(MainButton(quiet: true)) }
                    }
                }
            }
            .padding(16)
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.image]) { result in attempt { use(try result.get()) } }
        }
    }

    private func use(_ file: URL) {
        Task {
            do {
                try await profile.setPicture(from: file)
                problem = nil
            } catch { show(error) }
        }
    }

    private func attempt(_ work: () throws -> Void) {
        do {
            try work()
            problem = nil
        } catch { show(error) }
    }

    private func show(_ error: Error) {
        problem = error is ProfilePicture.Unreadable ? error.localizedDescription : tr("File error: \(error.localizedDescription)")
        AccessibilityNotification.Announcement(problem ?? "").post()
    }
}

extension View {
    func inputSurface() -> some View {
        padding(.horizontal, 12).frame(height: 34).background(Color(\.text).opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

// MARK: Appearance

private struct AppearanceSettings: View {
    @AppStorage(Preference.glass) private var level = GlassLevel.buttons.rawValue
    @AppStorage(Preference.transparency) private var transparency = 0.7
    @AppStorage(Preference.appearance) private var appearance = "system"
    @Environment(\.accessibilityReduceTransparency) private var reduce

    var body: some View {
        Card {
            SettingRow(title: tr("Theme")) {
                Choice(label: tr("Theme"), value: $appearance, options: [("system", tr("Same as system")), ("light", tr("Light")), ("dark", tr("Dark"))])
            }
        }
        Card(title: tr("Glass"), note: reduce ? tr("The system is set to reduce transparency, so glass is off.") : nil) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(GlassLevel.allCases) { choice in
                    Button { level = choice.rawValue } label: { option(choice) }
                        .buttonStyle(.press).accessibilityAddTraits(level == choice.rawValue ? .isSelected : [])
                }
            }
            .padding(16).animation(.easeOut(duration: 0.15), value: level)
            SettingRow(title: tr("Transparency")) {
                Slider(value: $transparency, in: 0...1) { Text(tr("Transparency")) }.labelsHidden().frame(width: 240)
            }
            .disabled(level == GlassLevel.off.rawValue).opacity(level == GlassLevel.off.rawValue ? 0.45 : 1)
        }
        .disabled(reduce)
    }

    private func option(_ choice: GlassLevel) -> some View {
        let selected = level == choice.rawValue
        return VStack(spacing: 8) {
            GlassPreview(level: choice, transparency: transparency)
                .frame(height: 78)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(\.line)))
                .padding(3)
                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color(\.accent), lineWidth: 2).opacity(selected ? 1 : 0))
            Text(choice.name).font(.system(size: 12.5, weight: selected ? .semibold : .regular)).foregroundStyle(Color(selected ? \.text : \.secondary))
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity).contentShape(Rectangle())
    }
}

/// A small window over a wallpaper. Drawn, because real glass would need something real behind it.
private struct GlassPreview: View {
    let level: GlassLevel
    let transparency: Double

    private func opacity(_ part: GlassLevel) -> Double { level.rawValue >= part.rawValue ? 1 - transparency * 0.85 : 1 }

    var body: some View {
        ZStack {
            wallpaper
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach([18.0, 13, 16], id: \.self) { line(width: $0) }
                }
                .padding(6).frame(maxHeight: .infinity, alignment: .top).frame(width: 32)
                .background(Color(\.sidebar).opacity(opacity(.sidebar)), in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(\.ring).opacity(0.4), lineWidth: 0.5))
                .padding(3)
                VStack(alignment: .leading, spacing: 5) {
                    ForEach([26.0, 38, 34], id: \.self) { line(width: $0) }
                }
                .padding(.top, 16).padding(.leading, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .overlay(alignment: .topTrailing) { buttons.padding(4) }
            }
            .background { Color(\.content).opacity(opacity(.window)).mask { hole } }
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .padding(.horizontal, 9).padding(.vertical, 8)
        }
        .accessibilityHidden(true)
    }

    private var wallpaper: some View {
        LinearGradient(colors: [Color(\.accent), Color(\.accent).opacity(0.35), Color(\.ring)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// The window without the place of the sidebar, as in the real one.
    private var hole: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: 38).overlay {
                Rectangle().overlay { RoundedRectangle(cornerRadius: 5).padding(3).blendMode(.destinationOut) }.compositingGroup()
            }
            Rectangle()
        }
    }

    private var buttons: some View {
        Capsule().fill(Color(\.content).opacity(opacity(.buttons)))
            .background { if level.rawValue >= GlassLevel.buttons.rawValue { wallpaper.clipShape(Capsule()).opacity(0.6) } }
            .overlay(Capsule().strokeBorder(Color(\.ring).opacity(0.6), lineWidth: 0.5))
            .frame(width: 22, height: 9)
    }

    private func line(width: CGFloat) -> some View { Capsule().fill(Color(\.text).opacity(0.35)).frame(width: width, height: 2.5) }
}

// MARK: Sidebar

private struct SidebarSettings: View {
    @AppStorage(Preference.hiddenParts) private var hidden = SidebarParts()
    @AppStorage(Preference.sidebarCounts) private var counts = true

    var body: some View {
        Card(title: tr("Show in the sidebar"), note: tr("Click the name of a section in the sidebar to fold it. Hidden sections stay in your notes and in search.")) {
            ForEach(SidebarPart.allCases) { part in
                SwitchRow(title: part.name, isOn: Binding(get: { !hidden[part] }, set: { hidden[part] = !$0 }))
            }
        }
        Card {
            SwitchRow(title: tr("Counts"), detail: tr("The number of notes and tasks next to each name"), isOn: $counts)
        }
    }
}

// MARK: Editor

private struct EditorSettings: View {
    @AppStorage(Preference.textSize) private var textSize = Double(MarkdownStyle.size)
    @AppStorage(Preference.lineWidth) private var lineWidth = Double(EditorColumn.widest)
    @AppStorage(Preference.caretWidth) private var width = CaretWidth.regular.rawValue
    @AppStorage(Preference.caretColor) private var color = CaretColor.blue.rawValue
    @AppStorage(Preference.caretBlinks) private var blinks = true
    @AppStorage(Preference.similarNotes) private var similar = true
    private let text = TextStyleSetting()
    private let writing = WritingHelpSetting()

    var body: some View {
        Card {
            StylePreview(text: Self.sample, look: MarkdownLook(scale: textSize / MarkdownStyle.size, style: text.style))
                .padding(.horizontal, 24).padding(.top, 6).padding(.bottom, 18).accessibilityHidden(true)
        }
        Card(title: tr("Text")) {
            SettingRow(title: tr("Font")) { Select(label: tr("Font"), value: text.$face, options: TextFace.allCases.map { ($0, $0.name) }) }
            SettingRow(title: tr("Text size")) {
                HStack(spacing: 10) {
                    Slider(value: $textSize, in: 12...24, step: 1) { Text(tr("Text size")) }.labelsHidden().frame(width: 220)
                    Text("\(Int(textSize))").font(.system(size: 13)).monospacedDigit().foregroundStyle(Color(\.secondary)).frame(width: 20, alignment: .trailing)
                }
            }
            SettingRow(title: tr("Headings")) { Choice(label: tr("Headings"), value: text.$headings, options: [(0.85, tr("Small")), (1, tr("Normal")), (1.25, tr("Large"))]) }
            SettingRow(title: tr("Line spacing")) { Choice(label: tr("Line spacing"), value: text.$lines, options: [(0.88, tr("Tight")), (1, tr("Normal")), (1.18, tr("Loose"))]) }
            SettingRow(title: tr("Space between paragraphs")) {
                Choice(label: tr("Space between paragraphs"), value: text.$paragraphs, options: [(0.55, tr("Small")), (1, tr("Normal")), (1.7, tr("Large"))])
            }
            SettingRow(title: tr("Line width")) {
                Choice(label: tr("Line width"), value: $lineWidth, options: [(480, tr("Narrow")), (Double(EditorColumn.widest), tr("Normal")), (760, tr("Wide")), (980, tr("Widest"))])
            }
        }
        Card(title: tr("Writing")) {
            SwitchRow(title: tr("Always show Markdown signs"), detail: tr("Otherwise only in the paragraph with the cursor"), isOn: text.$showsSigns)
            SwitchRow(title: tr("Words into dates"), detail: tr("Turns @today, @tomorrow or @friday into the date"), isOn: writing.$dates)
            SwitchRow(title: tr("Check spelling"), isOn: writing.$spelling)
            SwitchRow(title: tr("Check grammar"), detail: tr("Only in languages that macOS supports"), isOn: writing.$grammar)
            SwitchRow(title: tr("Correct spelling automatically"), isOn: writing.$correction)
            SwitchRow(title: tr("Replace text"), detail: tr("Your replacements from System Settings › Keyboard"), isOn: writing.$replacements)
            SwitchRow(title: tr("Smart quotes"), detail: tr("Not in code"), isOn: writing.$quotes)
            SwitchRow(title: tr("Smart dashes"), detail: tr("Two hyphens become a dash. Not in code"), isOn: writing.$dashes)
        }
        Card(title: tr("Text cursor"), note: CaretLook.systemStopsBlinking ? tr("The system is set to a cursor that does not blink.") : nil) {
            HStack(spacing: 1) {
                Text(tr("This is how you write")).font(Font(text.face.font(textSize)))
                CaretPreview().frame(width: CGFloat(width), height: CaretLook.rect(x: 0, baseline: 0, size: textSize, width: 1).height)
            }
            .frame(maxWidth: .infinity).frame(height: 72).accessibilityHidden(true)
            SettingRow(title: tr("Thickness")) { Choice(label: tr("Thickness"), value: $width, options: CaretWidth.allCases.map { ($0.rawValue, $0.name) }) }
            SettingRow(title: tr("Color")) { Choice(label: tr("Color"), value: $color, options: CaretColor.allCases.map { ($0.rawValue, $0.name) }) }
            SwitchRow(title: tr("Blinking"), isOn: $blinks).disabled(CaretLook.systemStopsBlinking)
        }
        Card(title: tr("Below a note")) {
            SwitchRow(title: tr("Similar notes"), detail: tr("Notes about the same things that are not linked yet"), isOn: $similar)
        }
        Card {
            SettingRow(title: tr("Standard look")) {
                Button(tr("Reset"), action: reset).buttonStyle(MainButton(quiet: true)).fixedSize()
                    .disabled(text.style == TextStyle() && textSize == Double(MarkdownStyle.size) && lineWidth == Double(EditorColumn.widest))
            }
        }
    }

    private static var sample: String {
        "## \(tr("Trip to the mountains"))\n\(tr("We leave **early in the morning**, before the traffic, and stop for breakfast on the way."))\n\n- [ ] \(tr("Buy the tickets"))\n- [x] \(tr("Check the weather"))"
    }

    private func reset() {
        (textSize, lineWidth) = (Double(MarkdownStyle.size), Double(EditorColumn.widest))
        let standard = TextStyle()
        (text.face, text.lines, text.paragraphs, text.headings, text.showsSigns) = (standard.face, standard.lines, standard.paragraphs, standard.headings, standard.showsSigns)
    }
}

/// A piece of a note, drawn by the engine of the editor.
private struct StylePreview: NSViewRepresentable {
    let text: String
    let look: MarkdownLook

    final class Holder {
        let engine = MarkdownEngine(width: 400)
        lazy var view = NSTextView(frame: .zero, textContainer: engine.container)
    }

    func makeCoordinator() -> Holder { Holder() }

    func makeNSView(context: Context) -> NSTextView {
        let view = context.coordinator.view
        (view.isEditable, view.isSelectable, view.drawsBackground) = (false, false, false)
        (view.isVerticallyResizable, view.isHorizontallyResizable, view.textContainerInset) = (true, false, .zero)
        context.coordinator.engine.forgetCaret()
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        let engine = context.coordinator.engine
        if view.string != text { view.string = text }
        engine.set(look: look)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width < .infinity else { return nil }
        let engine = context.coordinator.engine
        engine.container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        engine.layout.ensureLayout(for: engine.container)
        return CGSize(width: width, height: engine.layout.usedRect(for: engine.container).height)
    }
}

// MARK: Sync

private struct SyncSettings: View {
    let model: AppModel
    @State private var address = ""

    var body: some View {
        Group {
            if let git = model.git, git.connected {
                Card(title: tr("Sync with Git")) {
                    SettingRow(title: tr("Repository"), detail: git.remote ?? tr("only on this Mac")) {
                        Button(model.syncing ? tr("Syncing") : tr("Sync")) { Task { await model.sync() } }.buttonStyle(MainButton()).disabled(model.syncing)
                    }
                    SettingRow(title: tr("Branch")) { value(git.branch) }
                    SettingRow(title: tr("Changed files")) { value("\(git.changedFiles)") }
                }
            } else {
                Card(title: tr("Sync with Git"), note: tr("Git on this Mac handles signing in. Noter stores no passwords. Notes go to the repository without encryption.")) {
                    HStack(spacing: 10) {
                        TextField(tr("Repository address"), text: $address, prompt: Text(verbatim: "git@github.com:me/notes.git"))
                            .textFieldStyle(.plain).font(.system(size: 14)).onSubmit(connect).inputSurface()
                        Button(tr("Connect"), action: connect).buttonStyle(MainButton()).disabled(model.vault == nil || model.syncing || address.isEmpty)
                    }
                    .padding(16)
                }
            }
        }
        .task { await model.updateGit() }
        EncryptedSyncSettings(model: model)
    }

    private func connect() {
        guard !address.isEmpty else { return }
        Task { await model.connectGit(address) }
    }

    private func value(_ text: String) -> some View { Text(text).font(.system(size: 14)).foregroundStyle(Color(\.secondary)).textSelection(.enabled) }
}

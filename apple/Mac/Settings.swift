import SwiftUI

struct SettingsView: View {
    let model: AppModel
    @AppStorage(Preference.appearance) private var appearance = "system"
    @AppStorage(Language.key) private var language = Language.en.rawValue
    @State private var languageChanged = false

    var body: some View {
        TabView {
            GeneralSettings(model: model, languageChanged: $languageChanged).page("general \(language)")
                .tabItem { Label(tr("General"), systemImage: "gearshape") }
            AppearanceSettings().page("appearance \(language)")
                .tabItem { Label(tr("Appearance"), systemImage: "circle.lefthalf.filled") }
            EditorSettings().page("editor \(language)")
                .tabItem { Label(tr("Editor"), systemImage: "textformat") }
            SyncSettings(model: model).page("sync \(language)")
                .tabItem { Label(tr("Sync"), systemImage: "arrow.triangle.2.circlepath") }
        }
        .frame(width: 560)
        .tint(Color(\.accent))
        .preferredColorScheme(Preference.colorScheme(appearance))
    }
}

private extension View {
    /// A tab as tall as its content, built again when the language in its `id` changes. Tabs with the same `id` share one label.
    func page(_ id: String) -> some View {
        formStyle(.grouped).scrollDisabled(true).fixedSize(horizontal: false, vertical: true).id(id)
    }
}

struct GeneralSettings: View {
    let model: AppModel
    @Binding var languageChanged: Bool
    @AppStorage(Language.key) private var language = Language.en.rawValue

    var body: some View {
        Form {
            ProfileSettings()
            Section {
                Picker(tr("Language"), selection: $language) { ForEach(Language.allCases) { Text($0.name).tag($0.rawValue) } }
                    .onChange(of: language) { Language.current.apply(); languageChanged = true }
            } footer: {
                if languageChanged { note(tr("System menus change after Noter is opened again.")) }
            }
            Section {
                LabeledContent {
                    Button(model.vault == nil ? tr("Choose Folder") : tr("Change…")) { Task { await model.chooseVault() } }
                } label: {
                    Text(tr("Notes folder"))
                    if let vault = model.vault {
                        Text((vault.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    }
                }
            }
        }
    }
}

struct AppearanceSettings: View {
    @AppStorage(Preference.glass) private var level = GlassLevel.buttons.rawValue
    @AppStorage(Preference.transparency) private var transparency = 0.7
    @AppStorage(Preference.appearance) private var appearance = "system"
    @Environment(\.accessibilityReduceTransparency) private var reduce

    var body: some View {
        Form {
            Section {
                Picker(tr("Theme"), selection: $appearance) {
                    Text(tr("Same as system")).tag("system")
                    Text(tr("Light")).tag("light")
                    Text(tr("Dark")).tag("dark")
                }
                .pickerStyle(.segmented)
            }
            Section(tr("Glass")) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(GlassLevel.allCases) { choice in
                        Button { level = choice.rawValue } label: { option(choice) }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(level == choice.rawValue ? .isSelected : [])
                    }
                }
                .padding(.vertical, 6)
                Slider(value: $transparency, in: 0...1) { Text(tr("Transparency")) }.disabled(level == GlassLevel.off.rawValue)
            }
            .disabled(reduce)
            if reduce { note(tr("The system is set to reduce transparency, so glass is off.")) }
        }
    }

    private func option(_ choice: GlassLevel) -> some View {
        let selected = level == choice.rawValue
        return VStack(spacing: 8) {
            GlassPreview(level: choice, transparency: transparency)
                .frame(height: 74)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(\.line)))
                .padding(3)
                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color(\.accent), lineWidth: 2).opacity(selected ? 1 : 0))
            Text(choice.name).font(.system(size: 12, weight: selected ? .semibold : .regular))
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

struct EditorSettings: View {
    @AppStorage(Preference.textSize) private var textSize = Double(MarkdownStyle.size)
    @AppStorage(Preference.lineWidth) private var lineWidth = Double(EditorColumn.widest)

    var body: some View {
        Form {
            Section {
                LabeledContent(tr("Text size")) {
                    HStack(spacing: 10) {
                        Slider(value: $textSize, in: 13...20, step: 1) { Text(tr("Text size")) }.labelsHidden()
                        Text("\(Int(textSize))").monospacedDigit().foregroundStyle(.secondary).frame(width: 20, alignment: .trailing)
                    }
                    .frame(width: 260)
                }
                Picker(tr("Line width"), selection: $lineWidth) {
                    Text(tr("Narrow")).tag(480.0)
                    Text(tr("Normal")).tag(Double(EditorColumn.widest))
                    Text(tr("Wide")).tag(760.0)
                }
                .pickerStyle(.segmented)
            }
            CaretSettings()
        }
    }
}

struct SyncSettings: View {
    let model: AppModel
    @State private var address = ""

    var body: some View {
        Form {
            Section(tr("Sync with Git")) {
                if let git = model.git, git.connected {
                    LabeledContent(tr("Repository"), value: git.remote ?? tr("only on this Mac"))
                    LabeledContent(tr("Branch"), value: git.branch)
                    LabeledContent(tr("Changed files"), value: "\(git.changedFiles)")
                    Button(tr("Sync")) { Task { await model.sync() } }.disabled(model.syncing)
                } else {
                    TextField(tr("Repository address"), text: $address, prompt: Text(verbatim: "git@github.com:ja/notatki.git"))
                    note(tr("Git on this Mac handles signing in. Noter stores no passwords. Notes go to the repository without encryption."))
                    Button(tr("Connect")) { Task { await model.connectGit(address) } }.disabled(model.vault == nil || model.syncing)
                }
            }
        }
        .task { await model.updateGit() }
    }
}

private func note(_ text: String) -> some View {
    Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
}

import AppKit
import NoterCore
import SwiftUI

/// The first screen: a new folder, or one that already holds notes.
struct Welcome: View {
    let model: AppModel
    /// From the bundle: right after installing, the system still answers with a blank icon.
    private static let icon = Bundle.main.url(forResource: "AppIcon", withExtension: "icns").flatMap { NSImage(contentsOf: $0) } ?? NSApp.applicationIconImage ?? NSImage()
    @AppStorage(Language.key) private var language = Language.en.rawValue

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: Self.icon).resizable().frame(width: 92, height: 92).accessibilityHidden(true)
            Text(tr("Welcome to Noter")).font(.system(size: 30, weight: .bold)).tracking(-0.6).padding(.top, 12)
            Text(tr("Your notes are ordinary Markdown files in a folder you choose. They stay yours and open in any editor."))
                .font(.system(size: 15)).lineSpacing(3).foregroundStyle(Color(\.secondary)).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 8).padding(.bottom, 30)
            VStack(spacing: 10) {
                WayIn(symbol: "folder.badge.plus", title: tr("Start with a new folder"), detail: tr("With a short note that shows the basics")) { Task { await model.createVault() } }
                WayIn(symbol: "folder", title: tr("Open a folder with notes"), detail: tr("Also from Obsidian. Noter moves nothing and renames nothing.")) { Task { await model.chooseVault() } }
            }
            Choice(label: tr("Language"), value: $language, options: Language.allCases.map { ($0.rawValue, $0.name) })
                .onChange(of: language) { Language.current.apply() }.padding(.top, 34)
        }
        .frame(width: 440).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PaneBackground(color: \.content, from: .window))
    }
}

private struct WayIn: View {
    let symbol: String
    let title: String
    let detail: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: symbol).font(.system(size: 20, weight: .light)).foregroundStyle(Color(\.accent)).frame(width: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 15, weight: .semibold))
                    Text(detail).font(.system(size: 13)).foregroundStyle(Color(\.secondary)).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color(\.ring))
            }
            .padding(.horizontal, 18).frame(minHeight: 72)
            .background(Color(hovered ? \.selection : \.block), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }.animation(.easeOut(duration: 0.12), value: hovered)
    }
}

extension AppModel {
    func createVault() async {
        let panel = NSSavePanel()
        panel.nameFieldLabel = tr("Folder name:")
        panel.nameFieldStringValue = tr("My notes")
        panel.prompt = tr("Create")
        panel.directoryURL = .documentsDirectory
        if panel.runModal() == .OK, let url = panel.url { await createVault(at: url) }
    }

    func createVault(at url: URL) async {
        do {
            // Fails when something is already there: the system offers to replace it, and Noter never does.
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        } catch {
            return message = tr("The folder could not be created: \(error.localizedDescription)")
        }
        await open(url)
        guard vault == url, let path = await newNote(in: "", title: tr("Start here"), text: Self.firstNote) else { return }
        await show(path)
    }

    /// Every line works: the reader learns by clicking and changing it.
    static var firstNote: String {
        [
            tr("Click anywhere and write. Noter saves by itself."), "",
            "- [ ] " + tr("Tick this box"),
            "- [ ] " + tr("Type / on an empty line to insert a table, a date or a picture"),
            "- [ ] " + tr("Press ⌘K to find a note or a command"),
            "- [ ] " + tr("Press ⌃⌥N in any app to write something down"), "",
            tr("Link notes with two square brackets, like [[Ideas]]. Mark a subject with a #tag."), "",
            tr("This note is an ordinary file. Delete it when you no longer need it."), "",
        ].joined(separator: "\n")
    }
}

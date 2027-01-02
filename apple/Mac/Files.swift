import NoterCore
import Quartz
import SwiftUI
import UniformTypeIdentifiers

/// What can be dropped on a folder: files from other apps, or a note or a file from a list in Noter.
nonisolated enum Dropped: Transferable {
    case outside(URL)
    /// Paths, one on each line.
    case inside(String)

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(importing: { (url: URL) in Self.outside(url) })
        ProxyRepresentation(importing: { (path: String) in Self.inside(path) })
    }
}

extension AppModel {
    /// The file on screen in place of a note. It goes away together with the file.
    var openFile: VaultFile? { file.flatMap { path in files.first { $0.path == path } } }

    /// Files next to the notes in the list. Those in other folders belong to their folders.
    var visibleFiles: [VaultFile] {
        switch place {
        case .all: files.filter { !$0.path.contains("/") }
        case .folder(let folder): files.filter { $0.path.hasPrefix(folder + "/") }
        default: []
        }
    }

    /// The folder where something new goes.
    var currentFolder: String { if case .folder(let folder) = place { folder } else { "" } }

    func show(file path: String) async {
        await saveNow()
        // Two notes cannot be saved into each other, so an unsolved one stays on screen.
        guard document?.conflict == nil else { return message = tr("Resolve the conflict in this note first.") }
        document = nil
        file = path
        if place.showsNotesBeside || !place.hasList { place = .all }
    }

    func drop(_ items: [Dropped], on folder: String) {
        Task {
            var outside: [URL] = []
            for item in items {
                switch item {
                case .inside(let paths): await move(paths.components(separatedBy: "\n"), to: folder)
                // A web address dropped by mistake is not a file.
                case .outside(let url): if url.isFileURL { outside.append(url) }
                }
            }
            await add(outside, to: folder)
        }
    }

    /// Copies files into a folder. One that cannot be read does not stop the others.
    func add(_ urls: [URL], to folder: String) async {
        guard !urls.isEmpty else { return }
        var added: [String] = []
        var failed: [String] = []
        for url in urls {
            let source = url.path(percentEncoded: false)
            do { added += try await run(.writing([folder.isEmpty ? url.lastPathComponent : "\(folder)/\(url.lastPathComponent)"])) { try $0.addFile(source: source, folder: folder) } } catch { failed.append(url.lastPathComponent) }
        }
        await reload()
        if !failed.isEmpty { return message = tr("These files could not be added: \(failed.joined(separator: ", ")).") }
        guard added.count == 1, let path = added.first else { return message = tr("Files added: \(added.count)") }
        path.lowercased().hasSuffix(".md") ? await show(path) : await show(file: path)
    }

    func chooseFiles(for folder: String) {
        let panel = NSOpenPanel()
        (panel.allowsMultipleSelection, panel.canChooseDirectories) = (true, true)
        panel.prompt = tr("Add")
        panel.message = folder.isEmpty ? tr("Files are copied to your notes folder.") : tr("Files are copied to “\(Self.title(of: folder))”.")
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await add(urls, to: folder) }
    }

    /// Puts files into the open note, in the order they were chosen.
    func attach(_ urls: [URL]) async {
        guard let note = document?.path else { return }
        var links: [String] = []
        var failed: [String] = []
        for url in urls {
            let source = url.path(percentEncoded: false)
            do { links.append(try await run(.writing(["attachments/\(url.lastPathComponent)"])) { try $0.attachFile(source: source, note: note) }) } catch { failed.append(url.lastPathComponent) }
        }
        // Copying took a moment, and the user may be in another note by now.
        if document?.path == note, !links.isEmpty { editor.insert(links.joined(separator: "\n") + "\n") }
        await reload()
        if !failed.isEmpty { message = tr("These files could not be added: \(failed.joined(separator: ", ")).") }
    }

    func copyLink(to path: String) async {
        guard let link = await attempt({ try $0.linkTo(path: path) }) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
    }
}

extension VaultFile {
    var name: String { NotesModel.title(of: path) }
    var symbol: String {
        guard let type = UTType(filenameExtension: (path as NSString).pathExtension) else { return "doc" }
        return if type.conforms(to: .image) { "photo" }
        else if type.conforms(to: .pdf) { "doc.richtext" }
        else if type.conforms(to: .audio) { "waveform" }
        else if type.conforms(to: .movie) { "film" }
        else if type.conforms(to: .archive) { "doc.zipper" }
        else if type.conforms(to: .spreadsheet) || type.conforms(to: .commaSeparatedText) { "tablecells" }
        else if type.conforms(to: .presentation) { "rectangle.on.rectangle" }
        else { "doc" }
    }
    var detail: String {
        let changed = Date(timeIntervalSince1970: Double(modifiedMs) / 1000)
        // A file that is not downloaded has no date yet.
        let day = modifiedMs < 0 ? tr("Not downloaded yet") : changed.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: Language.current.locale))
        return "\(day) · \(Int64(size).formatted(.byteCount(style: .file).locale(Language.current.locale)))"
    }
}

struct FileRow: View {
    let model: AppModel
    let file: VaultFile

    var body: some View {
        let selected = model.file == file.path
        Button { Task { await model.show(file: file.path) } } label: {
            HStack(spacing: 10) {
                Image(systemName: file.symbol).font(.system(size: 14)).foregroundStyle(Color(\.secondary)).frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name).font(.system(size: 13.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    Text(file.detail).font(.system(size: 12)).foregroundStyle(Color(\.secondary)).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .hoverSurface(selected: selected).contentShape(Rectangle())
        }
        .buttonStyle(.press)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .draggable(file.path)
        .contextMenu { FileMenu(model: model, file: file) }
    }
}

private struct FileMenu: View {
    let model: AppModel
    let file: VaultFile

    var body: some View {
        Button(tr("Copy link for a note")) { Task { await model.copyLink(to: file.path) } }
        Menu(tr("Move to")) {
            Button(tr("Main folder")) { Task { await model.move(file.path, to: "") } }
            ForEach(model.folders, id: \.self) { folder in Button(folder) { Task { await model.move(file.path, to: folder) } } }
        }
        if let vault = model.vault {
            Button(tr("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([vault.appending(path: file.path)]) }
        }
        Divider()
        Button(tr("Move to Trash")) { Task { await model.delete(file.path) } }
    }
}

/// A file in place of a note: its preview, name and the notes that link to it.
struct FileView: View {
    let model: AppModel
    let file: VaultFile
    @Environment(\.windowButtons) private var windowButtons
    @State private var name = ""
    @State private var links: [Backlink] = []
    @FocusState private var naming: Bool

    private var stem: String { (file.name as NSString).deletingPathExtension }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Spacer()
                if let vault = model.vault {
                    Button(tr("Open")) { NSWorkspace.shared.open(vault.appending(path: file.path)) }.buttonStyle(MainButton(quiet: true)).fixedSize()
                }
                Menu { FileMenu(model: model, file: file) } label: { Image(systemName: "ellipsis").font(.system(size: 14.5)).frame(width: 34, height: 34).contentShape(Circle()) }
                    .menuStyle(.button).buttonStyle(.icon).menuIndicator(.hidden).fixedSize().accessibilityLabel(tr("More"))
            }
            .padding(.leading, 10 + windowButtons).padding(.trailing, 13).frame(height: 53)
            VStack(alignment: .leading, spacing: 6) {
                TextField(tr("File name"), text: $name).textFieldStyle(.plain).font(.system(size: 24, weight: .bold)).tracking(-0.4).focused($naming)
                    .onSubmit { commit() }.onExitCommand { name = stem; naming = false }
                    .onChange(of: naming) { if !naming { commit() } }
                Text([(file.path as NSString).pathExtension.uppercased(), file.detail].filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 13)).foregroundStyle(Color(\.secondary))
                if !links.isEmpty {
                    HStack(spacing: 8) {
                        Text(tr("Linked from")).foregroundStyle(Color(\.secondary))
                        ForEach(Array(Set(links.map(\.path))).sorted().prefix(4), id: \.self) { path in
                            Button(NotesModel.title(of: path)) { Task { await model.show(path) } }.buttonStyle(.press).foregroundStyle(Color(\.accent)).lineLimit(1)
                        }
                    }
                    .font(.system(size: 13)).padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 32).padding(.bottom, 16)
            if let vault = model.vault {
                FilePreview(url: vault.appending(path: file.path), changed: file.modifiedMs)
                    .clipShape(RoundedRectangle(cornerRadius: 12)).padding(.horizontal, 24).padding(.bottom, 24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PaneBackground(color: \.content, from: .window))
        .onAppear { name = stem }
        .onChange(of: file.path) { name = stem }
        .task(id: file.path) {
            let path = file.path
            links = (try? await model.run { try $0.fileLinks(path: path) }) ?? []
        }
    }

    private func commit() {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty, wanted != stem else { return name = stem }
        let path = file.path
        Task {
            await model.move(path, to: path.contains("/") ? String(path[..<path.lastIndex(of: "/")!]) : "", title: wanted)
            name = stem
        }
    }
}

/// Quick Look, the same preview as in Finder. It only shows a file and never runs it.
private struct FilePreview: NSViewRepresentable {
    let url: URL
    let changed: Int64

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.shouldCloseWithWindow = false
        view.autostarts = false
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL) as URL? != url { view.previewItem = url as NSURL } else if context.coordinator.changed != changed { view.refreshPreviewItem() }
        context.coordinator.changed = changed
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: Coordinator) { view.close() }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var changed: Int64 = 0 }
}

private struct FileDrop: ViewModifier {
    let model: AppModel
    let folder: String
    @State private var over = false

    func body(content: Content) -> some View {
        content
            .dropDestination(for: Dropped.self) { items, _ in
                model.drop(items, on: folder)
                return !items.isEmpty
            } isTargeted: { over = $0 }
            .overlay {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color(\.accent), lineWidth: 2).background(Color(\.accent).opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                    .opacity(over ? 1 : 0).animation(.easeOut(duration: 0.12), value: over).allowsHitTesting(false).accessibilityHidden(true)
            }
    }
}

extension View {
    /// Takes files from other apps and notes from the list, and shows where they would go.
    func takesFiles(_ model: AppModel, into folder: String) -> some View { modifier(FileDrop(model: model, folder: folder)) }
}

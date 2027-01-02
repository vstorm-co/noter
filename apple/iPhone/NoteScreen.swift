import NoterCore
import SwiftUI

struct NoteScreen: View {
    let model: PhoneModel
    let place: FilePlace
    @State private var editor = EditorProxy()
    @State private var linking = false
    @State private var picking: PictureSource?
    @State private var asksForPicture = false
    @State private var showsProperties = false
    @State private var showsHistory = false
    /// The outline, while it is open.
    @State private var headings: [Heading]?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let document = model.document, document.path == place.path {
                if let conflict = document.conflict {
                    ConflictScreen(title: tr("This note was changed in two places"), conflict: conflict) { text in Task { await model.resolveConflict(in: document, with: text) } }
                } else {
                    note(document)
                }
            } else {
                Unopened(model: model, path: place.path, blocking: model.document)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Also behind the keyboard and the buttons above it.
        .background { Color(\.content).ignoresSafeArea() }
        .navigationTitle("").navigationBarTitleDisplayMode(.inline).toolbar(.hidden, for: .tabBar)
        .task(id: "\(place.path)|\(model.waiting.contains(place.path))") { await model.show(place.path) }
        .onDisappear {
            // Its buttons are here.
            model.playback.close()
            Task { await model.saveNow() }
        }
        .sheet(isPresented: $linking) {
            NotePicker(model: model) { note in
                Task {
                    guard let target = await model.attempt({ try $0.linkTarget(path: note.path) }) else { return }
                    editor.insert("[[\(target)]]")
                    editor.focus()
                }
            }
        }
        .confirmationDialog(tr("Picture or file"), isPresented: $asksForPicture) {
            ForEach(PictureSource.available) { source in Button(source.title) { picking = source } }
        }
        .picturePicker($picking, onProblem: { model.message = $0 }) { pictures in Task { await add(pictures) } }
        .sheet(isPresented: $showsProperties) { if let document = model.document { PropertiesSheet(model: model, document: document) } }
        .sheet(isPresented: $showsHistory) { HistorySheet(model: model) }
    }

    private func add(_ pictures: [NewPicture]) async {
        let path = place.path
        guard let lines = await model.attach(pictures) else { return }
        // A large photo takes a while. The user may have left the note meanwhile.
        if model.document?.path == path, model.document?.conflict == nil, editor.insert(lines: lines) { editor.focus() } else {
            _ = await model.change(path) { $0 + ($0.isEmpty || $0.hasSuffix("\n") ? "" : "\n") + lines + "\n" }
        }
    }

    private func note(_ document: Document) -> some View {
        NoteEditor(
            document: document, proxy: editor,
            onChange: { model.edited($0) },
            onOpen: { target in Task { await model.open(target, from: document.path) } },
            onLink: { linking = true },
            onPicture: { if let source = $0 { picking = source } else { asksForPicture = true } },
            onRecord: { Task { await model.record(in: document.path) } },
            onAttach: { pictures in Task { await add(pictures) } },
            picture: { model.picture($0, ready: $1) },
            header: { NoteHeader(model: model, document: document, isNew: place.isNew, showsProperties: $showsProperties) { editor.focus() } },
            footer: { Backlinks(model: model, document: document) }
        )
        .ignoresSafeArea(.container, edges: .bottom)
        .sheet(isPresented: Binding(get: { headings != nil }, set: { if !$0 { headings = nil } })) {
            OutlineSheet(headings: headings ?? []) { heading in
                headings = nil
                editor.show(heading)
            }
        }
        .overlay(alignment: .bottom) {
            if let name = model.playback.recording { PlaybackBar(model: model, name: name, editor: editor).transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .animation(.smooth(duration: 0.24), value: model.playback.recording)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(tr("Record into this note"), systemImage: "mic") { Task { await model.record(in: document.path) } }.disabled(model.recorder.isActive)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu(tr("More"), systemImage: "ellipsis") {
                    Button(tr("Outline"), systemImage: "list.bullet.indent") { headings = editor.headings() }
                    Button(tr("Properties"), systemImage: "list.bullet.rectangle") { showsProperties = true }
                    Button(tr("Version history"), systemImage: "clock.arrow.circlepath") { showsHistory = true }
                    Button(tr("Show connections"), systemImage: "point.3.connected.trianglepath.dotted") { model.screens.append(.graph(around: place)) }
                    ForEach(model.recordingsToTranscribe, id: \.self) { name in
                        Button(tr("Transcribe “\(name.replacing(".m4a", with: ""))”"), systemImage: "waveform") { Task { await model.transcribe(name, in: document.path) } }
                    }
                    MoveMenu(model: model, path: document.path)
                    Button(tr("Copy link to note"), systemImage: "link") { Task { await model.copyAddress(of: document.path) } }
                    if let file = model.vault?.appending(path: document.path) { ShareLink(item: file) { Label(tr("Share"), systemImage: "square.and.arrow.up") } }
                    if let length = document.length { Section { Text(length) } }
                    Divider()
                    Button(tr("Move to Trash"), systemImage: "trash", role: .destructive) { dismiss(); Task { await model.delete(document.path) } }
                }
            }
        }
    }
}

private extension UIResponder {
    private static weak var first: UIResponder?

    /// Whether a field or a text has the keyboard, as the system sees it.
    static var writesText: Bool {
        first = nil
        UIApplication.shared.sendAction(#selector(tellFirst), to: nil, from: nil, for: nil)
        return first is any UITextInput
    }

    @objc private func tellFirst() { Self.first = self }
}

/// The headings of the note. A tap goes to one.
private struct OutlineSheet: View {
    let headings: [Heading]
    let onPick: (Heading) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let top = headings.map(\.level).min() ?? 1
        NavigationStack {
            List {
                ForEach(headings) { heading in
                    Button { onPick(heading) } label: {
                        Text(heading.title).font(heading.level == top ? .body.weight(.medium) : .body).foregroundStyle(Color(heading.level == top ? \.text : \.secondary)).lineLimit(2)
                            .padding(.leading, CGFloat(min(heading.level - top, 4)) * 18)
                            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).listRow()
                }
                if headings.isEmpty {
                    EmptyPlace(symbol: "list.bullet.indent", title: tr("No headings yet"), detail: tr("A line that starts with # becomes a heading and shows up here.")).listRow().listRowSeparator(.hidden)
                }
            }
            .pageList().navigationTitle(tr("Outline")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Close")) { dismiss() } } }
        }
        .tint(Color(\.accent)).presentationDetents([.medium, .large])
    }
}

/// A file that is not on screen yet, or cannot be.
struct Unopened: View {
    let model: PhoneModel
    let path: String
    /// Another open file. Its conflict has to be settled before this one opens.
    let blocking: Document?
    @State private var isLate = false

    var body: some View {
        ZStack {
            // Without any view here the tasks that open the file would not start.
            Color(\.content)
            if model.waiting.contains(path) {
                EmptyPlace(symbol: "icloud.and.arrow.down", title: tr("Downloading"), detail: tr("“\(PhoneModel.title(of: path))” opens here as soon as it is on this iPhone."))
            } else if let blocking, blocking.conflict != nil {
                EmptyPlace(symbol: "exclamationmark.triangle", title: tr("Resolve the conflict in “\(blocking.title)” first."), action: (tr("Open \(blocking.title)"), { model.push(blocking.path) }))
            } else if isLate {
                EmptyPlace(symbol: "doc.questionmark", title: tr("“\(PhoneModel.title(of: path))” is not here any more."), detail: tr("It may have been moved, renamed or deleted on another device."))
            }
        }
        .frame(maxHeight: .infinity)
        // Opening takes a moment, which is no reason to show an empty place.
        .task(id: path) { isLate = false; try? await Task.sleep(for: .seconds(1)); isLate = !Task.isCancelled }
    }
}

private struct NoteHeader: View {
    let model: PhoneModel
    let document: Document
    let isNew: Bool
    @Binding var showsProperties: Bool
    let onReturn: () -> Void
    @State private var title = ""
    @FocusState private var naming: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(tr("Title"), text: $title, axis: .vertical).font(.title.weight(.bold)).focused($naming).submitLabel(.next)
                .accessibilityAddTraits(.isHeader)
                .onChange(of: title) {
                    // A field of several lines puts Return into the text.
                    guard title.contains("\n") else { return }
                    title = title.replacing("\n", with: "")
                    // The field takes the keyboard away after this update when it is told first.
                    onReturn()
                }
                .onChange(of: naming) {
                    if naming {
                        if isNew, title == tr("Untitled") { Task { UIApplication.shared.sendAction(#selector(UIResponder.selectAll), to: nil, from: nil, for: nil) } }
                    } else {
                        rename()
                    }
                }
            properties
        }
        .foregroundStyle(Color(\.text)).tint(Color(\.accent))
        .onChange(of: document.path, initial: true) { title = document.title }
        .task {
            guard isNew, document.body.isEmpty else { return }
            // While the screen is still sliding in, the system may refuse the focus or take it back, and `naming` does not show that.
            var held = 0
            for _ in 0..<100 where held < 6 && !Task.isCancelled {
                if UIResponder.writesText {
                    held += 1
                } else {
                    held = 0
                    // Setting what is set already asks for nothing.
                    if naming { naming = false; await Task.yield() }
                    naming = true
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        .onDisappear(perform: rename)
    }

    private func rename() {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != document.title else { return title = document.title }
        Task {
            await model.move(document.path, to: document.folder, title: name)
            title = document.title
        }
    }

    @ViewBuilder private var properties: some View {
        let read = readProperties(text: document.frontmatter)
        if read.error != nil || !read.properties.isEmpty {
            Button { showsProperties = true } label: {
                FlowLayout {
                    if read.error != nil {
                        Pill(symbol: "exclamationmark.triangle", text: tr("Properties cannot be read"))
                    } else {
                        ForEach(read.properties, id: \.name) { property in
                            if property.isTags {
                                ForEach(property.values, id: \.self) { Pill(text: "#" + $0) }
                            } else if let value = property.values.first, !value.isEmpty, property.kind != .other {
                                switch property.kind {
                                case .date: Pill(symbol: "calendar", text: "\(property.title) \(Day.label(value))")
                                case .checkbox: Pill(symbol: value == "true" ? "checkmark.square" : "square", text: property.title)
                                default: Pill(text: "\(property.title): \(property.values.joined(separator: ", "))")
                                }
                            }
                        }
                        if read.properties.allSatisfy(\.values.isEmpty) { Pill(symbol: "list.bullet", text: tr("Properties")) }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(tr("Properties")).accessibilityHint(tr("Edit properties"))
        }
    }
}

private struct Backlinks: View {
    let model: PhoneModel
    let document: Document

    var body: some View {
        if let links = document.info?.backlinks, !links.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text(tr("Linked from")).font(.footnote.weight(.semibold)).foregroundStyle(Color(\.secondary)).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
                ForEach(links, id: \.path) { note in
                    Button { model.push(note.path) } label: {
                        Label(note.title, systemImage: "arrow.turn.up.left").lineLimit(1).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).overlay(alignment: .top) { Color(\.line).frame(height: 1) }
                }
            }
            .foregroundStyle(Color(\.text))
        }
    }
}

// MARK: Conflicts

/// Both versions of the places that differ. Nothing is written until each has an answer.
struct ConflictScreen: View {
    let title: String
    let conflict: SaveConflict
    let onResolve: (String) -> Void
    @State private var choices: [Int: SaveConflict.Choice] = [:]

    private var open: Int {
        conflict.chunks.indices.count { index in if case .conflict = conflict.chunks[index] { choices[index] == nil } else { false } }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(title).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                Text(conflict.detail).foregroundStyle(Color(\.secondary))
                ForEach(Array(conflict.chunks.enumerated()), id: \.offset) { index, chunk in
                    switch chunk {
                    case .agreed(let text): Text(text).foregroundStyle(Color(\.secondary)).lineLimit(5)
                    case .conflict(_, let ours, let theirs):
                        VStack(alignment: .leading, spacing: 10) {
                            side(conflict.names.ours, ours, index, .ours)
                            side(conflict.names.theirs, theirs, index, .theirs)
                            choice(tr("Keep Both"), index, .both).padding(.horizontal, 14).background(Color(\.block), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                    }
                }
            }
            .frame(maxWidth: 640, alignment: .leading).padding(20).frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            Button(open == 0 ? tr("Save") : tr("Left to choose: \(open)")) { onResolve(SaveConflict.text(conflict.chunks, choices)) }
                .buttonStyle(WideButton()).disabled(open > 0).opacity(open > 0 ? 0.5 : 1).padding(.horizontal, 20).padding(.bottom, 8)
        }
        .onChange(of: conflict) { choices = [:] }
    }

    private func side(_ name: String, _ text: String, _ index: Int, _ choice: SaveConflict.Choice) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            self.choice(name, index, choice)
            Text(text.isEmpty ? tr("deleted text") : text).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14).padding(.bottom, 14)
        .background(choices[index] == choice ? Color(\.added) : Color(\.block), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func choice(_ name: String, _ index: Int, _ choice: SaveConflict.Choice) -> some View {
        let chosen = choices[index] == choice
        return Button { choices[index] = choice } label: {
            HStack {
                Text(name).font(.subheadline.weight(.semibold))
                Spacer()
                Image(systemName: chosen ? "checkmark.circle.fill" : "circle").foregroundStyle(Color(chosen ? \.accent : \.ring))
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

// MARK: History

private struct HistorySheet: View {
    let model: PhoneModel
    @State private var versions: [Version]?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(versions ?? [], id: \.id) { version in
                NavigationLink {
                    VersionScreen(model: model, version: version) { dismiss() }
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(version.when)
                        Text(version.reason.name).font(.subheadline).foregroundStyle(Color(\.secondary))
                    }
                    .frame(minHeight: 44)
                }
                .listRow()
            }
            .pageList()
            .overlay { if versions?.isEmpty == true { EmptyPlace(symbol: "clock.arrow.circlepath", title: tr("No earlier versions"), detail: tr("Earlier versions appear after the first change to this note.")) } }
            .navigationTitle(tr("Version history")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Close")) { dismiss() } } }
        }
        .foregroundStyle(Color(\.text)).tint(Color(\.accent)).task { versions = await model.versions() }
    }
}

private struct VersionScreen: View {
    let model: PhoneModel
    let version: Version
    let onRestored: () -> Void
    @State private var lines: [DiffLine] = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text(tr("What changed since this version")).font(.subheadline).foregroundStyle(Color(\.secondary)).padding(.horizontal, 20).padding(.vertical, 12)
                ForEach(Array(DiffRow.folded(lines).enumerated()), id: \.offset) { _, row in
                    switch row {
                    case .gap(let count): Text(tr("Unchanged lines: \(count)")).font(.footnote).foregroundStyle(Color(\.secondary)).padding(.horizontal, 20).padding(.vertical, 8)
                    case .line(let line):
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(line.kind == .added ? "+" : line.kind == .removed ? "−" : " ").monospaced()
                                .accessibilityLabel(line.kind == .added ? tr("Added") : line.kind == .removed ? tr("Removed") : tr("Unchanged"))
                            Text(line.text.isEmpty ? " " : line.text).strikethrough(line.kind == .removed).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .foregroundStyle(Color(line.kind == .added ? \.text : \.secondary)).padding(.horizontal, 20).padding(.vertical, 6)
                        .background(line.kind == .same ? .clear : Color(line.kind == .added ? \.added : \.removed))
                    }
                }
            }
        }
        .background(Color(\.content)).navigationTitle(version.when).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(tr("Restore")) { Task { await model.restore(version: version.id); onRestored() } }.disabled(lines.allSatisfy { $0.kind == .same })
            }
        }
        .task { lines = await model.diff(version: version.id) }
    }
}

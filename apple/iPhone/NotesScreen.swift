import NoterCore
import SwiftUI

/// Recent notes, folders and tags, with search over all of them.
struct NotesScreen: View {
    let model: PhoneModel
    @State private var query = ""
    @State private var found: [NoteSummary] = []
    @State private var searched = ""
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        List {
            if query.isEmpty { library } else { results }
        }
        .pageList().refreshable { await model.refresh() }
        .navigationTitle(tr("Notes"))
        .searchable(text: $query, prompt: tr("Search notes"))
        .task(id: query) {
            guard !query.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let notes = await model.search(query)
            if !Task.isCancelled { (found, searched) = (notes, query) }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button(tr("New folder"), systemImage: "folder.badge.plus") { name = ""; naming = true } }
            SettingsButton(model: model)
        }
        .alert(tr("New folder"), isPresented: $naming) {
            TextField(tr("Name"), text: $name)
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Create")) { Task { await model.createFolder(name) } }
        }
        .newNoteButton(model)
    }

    @ViewBuilder private var results: some View {
        ForEach(found, id: \.path) { NoteRow(model: model, note: $0) }
        if found.isEmpty, searched == query { EmptyPlace(symbol: "magnifyingglass", title: tr("Nothing found")).listRow().listRowSeparator(.hidden) }
    }

    @ViewBuilder private var library: some View {
        if model.allNotes.isEmpty {
            EmptyPlace(symbol: "doc.text", title: tr("No notes here yet."), action: (tr("New Note"), { Task { await model.create() } })).listRow().listRowSeparator(.hidden)
        } else {
            SectionTitle(text: tr("Recent"))
            ForEach(model.allNotes.prefix(5), id: \.path) { NoteRow(model: model, note: $0) }
        }
        SectionTitle(text: tr("Folders"))
        PlaceRow(symbol: "doc.text", name: tr("All Notes"), count: model.allNotes.count) { model.screens.append(.all) }
        ForEach(model.folders.filter { $0 != "attachments" }, id: \.self) { folder in
            PlaceRow(symbol: "folder", name: PhoneModel.title(of: folder), count: model.notes.count { !$0.board && $0.path.hasPrefix(folder + "/") }, level: folder.count { $0 == "/" }) {
                model.screens.append(.folder(folder))
            }
        }
        PlaceRow(symbol: "point.3.connected.trianglepath.dotted", name: tr("Graph")) { model.screens.append(.graph(around: nil)) }
        PlaceRow(symbol: "trash", name: tr("Trash"), count: model.trash.count) { model.screens.append(.trash) }
        if !model.tags.isEmpty {
            SectionTitle(text: tr("Tags"))
            FlowLayout(spacing: 8, lineSpacing: 2) {
                ForEach(model.tags, id: \.tag) { item in
                    Button { model.screens.append(.tag(item.tag)) } label: {
                        Text("#" + item.tag).font(.subheadline).lineLimit(1).padding(.horizontal, 12).padding(.vertical, 7)
                            .background(Color(\.text).opacity(0.06), in: Capsule()).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel(item.tag)
                }
            }
            .listRow().listRowSeparator(.hidden)
        }
    }
}

private struct PlaceRow: View {
    let symbol: String
    let name: String
    var count: Int?
    var level = 0
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Image(systemName: symbol).foregroundStyle(Color(\.secondary)).frame(width: 24)
                Text(name).lineLimit(1)
                Spacer(minLength: 0)
                if let count { Text("\(count)").font(.subheadline).foregroundStyle(Color(\.secondary)).monospacedDigit() }
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color(\.ring)).accessibilityHidden(true)
            }
            .padding(.leading, CGFloat(level) * 20).frame(minHeight: 36).contentShape(Rectangle())
        }
        .buttonStyle(.plain).listRow()
    }
}

struct NoteList: View {
    let model: PhoneModel
    let title: String
    let notes: [NoteSummary]
    /// Nil when notes are not being chosen.
    @State private var chosen: Set<String>?
    @State private var tagging = false
    @State private var tag = ""

    var body: some View {
        List {
            ForEach(notes, id: \.path) { note in
                NoteRow(model: model, note: note, chosen: chosen?.contains(note.path)) { if chosen?.remove(note.path) == nil { chosen?.insert(note.path) } }
            }
            if notes.isEmpty { EmptyPlace(symbol: "doc.text", title: tr("No notes here yet.")).listRow().listRowSeparator(.hidden) }
        }
        .pageList().navigationTitle(chosen.map { tr("Chosen notes: \($0.count)") } ?? title).refreshable { await model.refresh() }.newNoteButton(model, isShown: chosen == nil)
        .toolbar {
            if !notes.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { Button(chosen == nil ? tr("Choose") : tr("Cancel")) { withAnimation(.smooth(duration: 0.24)) { chosen = chosen == nil ? [] : nil } } }
            }
            if let chosen {
                ToolbarItemGroup(placement: .bottomBar) {
                    Menu(tr("Move to"), systemImage: "folder") {
                        Button(tr("Main folder")) { act { await model.move($0, to: "") } }
                        ForEach(model.folders, id: \.self) { folder in Button(folder) { act { await model.move($0, to: folder) } } }
                    }
                    .disabled(chosen.isEmpty)
                    Button(tr("Add a tag"), systemImage: "tag") { tag = ""; tagging = true }.disabled(chosen.isEmpty)
                    Spacer()
                    Button(tr("Move to Trash"), systemImage: "trash") { act { await model.delete($0) } }.disabled(chosen.isEmpty)
                }
            }
        }
        .toolbar(chosen == nil ? .automatic : .hidden, for: .tabBar)
        .alert(tr("Add a tag"), isPresented: $tagging) {
            TextField(tr("Name"), text: $tag).textInputAutocapitalization(.never)
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Add")) { let tag = tag.trimmingCharacters(in: CharacterSet(charactersIn: "# ")); if !tag.isEmpty { act { await model.tag($0, with: tag) } } }
        }
    }

    private func act(_ work: @escaping ([String]) async -> Void) {
        let paths = notes.map(\.path).filter { chosen?.contains($0) == true }
        withAnimation(.smooth(duration: 0.24)) { chosen = nil }
        Task { await work(paths) }
    }
}

struct TrashScreen: View {
    let model: PhoneModel
    @State private var deleting: TrashItem?
    @State private var reading: TrashItem?

    var body: some View {
        List {
            ForEach(model.trash, id: \.id) { item in
                Button { if item.originalPath.hasSuffix(".md") { reading = item } } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(PhoneModel.title(of: item.originalPath)).font(.body.weight(.medium)).lineLimit(1)
                        Text(tr("Deleted \(Date(timeIntervalSince1970: Double(item.deletedAtMs) / 1000).formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Language.current.locale)))"))
                            .font(.subheadline).foregroundStyle(Color(\.secondary))
                    }
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain).listRow()
                .swipeActions(allowsFullSwipe: false) {
                    Button(tr("Delete Forever"), systemImage: "trash.slash") { deleting = item }.tint(.red)
                    restore(item).tint(Color(\.accent))
                }
                .contextMenu {
                    restore(item)
                    Button(tr("Delete Forever"), systemImage: "trash.slash", role: .destructive) { deleting = item }
                }
            }
            if model.trash.isEmpty {
                EmptyPlace(symbol: "trash", title: tr("The Trash is empty"), detail: tr("Deleted notes wait here until you remove them for good.")).listRow().listRowSeparator(.hidden)
            }
        }
        .pageList().navigationTitle(tr("Trash"))
        .confirmationDialog(tr("Delete forever?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { item in
            Button(tr("Delete Forever"), role: .destructive) { Task { await model.deleteForever(item) } }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { Text(tr("“\(PhoneModel.title(of: $0.originalPath))” will leave the Trash and cannot be restored.")) }
        .sheet(isPresented: Binding(get: { reading != nil }, set: { if !$0 { reading = nil } })) { if let item = reading { TrashedNote(model: model, item: item) } }
    }

    private func restore(_ item: TrashItem) -> some View {
        Button(tr("Restore"), systemImage: "arrow.uturn.backward") { Task { _ = await model.putBack(item) } }
    }
}

private struct TrashedNote: View {
    let model: PhoneModel
    let item: TrashItem
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView { Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(20) }
                .navigationTitle(PhoneModel.title(of: item.originalPath)).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(tr("Close")) { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button(tr("Restore")) { dismiss(); Task { _ = await model.putBack(item) } } }
                }
        }
        .tint(Color(\.accent)).task { text = await model.trashText(item) }
    }
}

extension View {
    /// Within reach of the thumb on every list of notes.
    func newNoteButton(_ model: PhoneModel, isShown: Bool = true) -> some View {
        overlay(alignment: .bottomTrailing) {
            Button { Task { await model.create() } } label: {
                Image(systemName: "square.and.pencil").font(.title3.weight(.medium)).frame(width: 56, height: 56).contentShape(Circle())
            }
            .buttonStyle(.plain).foregroundStyle(Color(\.accent)).glass(in: Circle()).padding(.trailing, 20).padding(.bottom, 16)
            .accessibilityLabel(tr("New Note")).opacity(isShown ? 1 : 0).disabled(!isShown)
        }
        .contentMargins(.bottom, 88, for: .scrollContent)
    }
}

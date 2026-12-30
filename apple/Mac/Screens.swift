import NoterCore
import SwiftUI

/// ⌘K: notes and actions in one list.
struct Palette: View {
    let model: AppModel
    @State private var query = ""
    @State private var found: [NoteSummary] = []
    @State private var selected = 0
    @FocusState private var focused: Bool

    private struct Item: Identifiable {
        let id: String
        let title: String
        let detail: String
        let symbol: String
        var tool: Tool?
        let run: () async -> Void
    }

    private var items: [Item] {
        var actions = [
            Item(id: "new", title: query.isEmpty ? tr("New Note") : tr("Create “\(query)”"), detail: "", symbol: "square.and.pencil") {
                await query.isEmpty ? model.create() : model.create(title: query)
            },
            Item(id: "today", title: tr("Today"), detail: "", symbol: "sun.max") { model.place = .today },
            Item(id: "calendar", title: SidebarPart.calendar.name, detail: "⌃⌘K", symbol: SidebarPart.calendar.symbol) { model.place = .calendar },
            Item(id: "graph", title: SidebarPart.graph.name, detail: "⌃⌘G", symbol: SidebarPart.graph.symbol) { model.place = .graph },
            Item(id: "ask", title: tr("Ask your notes"), detail: "⇧⌘K", symbol: "questionmark.bubble") { model.askNotes(query) },
            Item(id: "files", title: tr("Add Files…"), detail: "⇧⌘A", symbol: "doc.badge.plus") { model.chooseFiles(for: model.currentFolder) },
            Item(id: "trash", title: tr("Trash"), detail: "", symbol: "trash") { model.place = .trash },
            Item(id: "settings", title: tr("Settings"), detail: "⌘,", symbol: "gearshape") { model.openSettings() },
        ]
        if model.recorder.isActive {
            actions.append(Item(id: "record-stop", title: tr("Stop recording"), detail: "⇧⌘R", symbol: "stop.circle") { await model.finishRecording() })
        } else {
            actions.append(Item(id: "record", title: tr("Record a meeting"), detail: "⇧⌘R", symbol: "record.circle") { await model.record() })
        }
        if let note = model.document?.path {
            actions += model.recordingsToTranscribe.map { name in
                Item(id: "transcribe-" + name, title: tr("Transcribe “\(name.replacing(".m4a", with: ""))”"), detail: "", symbol: "text.bubble") { await model.transcribe(name, in: note) }
            }
            actions.append(Item(id: "attach", title: tr("Attach Files…"), detail: "", symbol: "paperclip") { model.editor.chooseFiles() })
            actions.append(Item(id: "export-pdf", title: tr("Export as PDF"), detail: "", symbol: "arrow.up.doc") { await model.export(note, as: .pdf) })
            actions.append(Item(id: "export-md", title: tr("Export as Markdown"), detail: "", symbol: "arrow.up.doc") { await model.export(note, as: .markdown) })
            actions.append(Item(id: "history", title: tr("Version history"), detail: "", symbol: "clock.arrow.circlepath") { model.panel = .history })
        }
        if model.git?.connected == true {
            actions.append(Item(id: "sync", title: tr("Sync"), detail: "Git", symbol: "arrow.triangle.2.circlepath") { await model.sync() })
        }
        actions += (model.tools ?? []).map { tool in
            let folder = model.document?.folder ?? ""
            return Item(id: "tool-" + tool.id, title: tool.logo == nil ? tr("Open terminal") : tr("Open \(tool.name)"),
                        detail: folder.isEmpty ? "" : tr("in \(folder)"), symbol: "terminal", tool: tool) { await model.start(tool) }
        }
        actions += model.templates.map { template in
            Item(id: "template-" + template.path, title: tr("New: \(template.title)"), detail: tr("template"), symbol: "doc.badge.plus") {
                await model.create(title: query.isEmpty ? template.title : query, template: template.path)
            }
        }
        let notes = (query.isEmpty ? Array(model.allNotes.prefix(6)) : found).map { note in
            Item(id: note.path, title: note.title, detail: note.path.contains("/") ? String(note.path[..<note.path.lastIndex(of: "/")!]) : "", symbol: note.board ? "rectangle.split.3x1" : "doc.text") {
                if [.today, .trash, .settings].contains(model.place) { model.place = .all }
                await model.show(note.path)
            }
        }
        if query.isEmpty { return notes + actions }
        let files = model.files.filter { $0.name.localizedStandardContains(query) }.prefix(8).map { file in
            Item(id: file.path, title: file.name, detail: file.path.contains("/") ? String(file.path[..<file.path.lastIndex(of: "/")!]) : "", symbol: file.symbol) { await model.show(file: file.path) }
        }
        var matching = actions.dropFirst().filter { $0.title.localizedStandardContains(query) }
        // A question is offered as one, also when no note has all its words.
        if query.contains(" "), let ask = actions.first(where: { $0.id == "ask" }) {
            matching.removeAll { $0.id == ask.id }
            let item = Item(id: ask.id, title: tr("Ask your notes: “\(query)”"), detail: ask.detail, symbol: ask.symbol, run: ask.run)
            return matching + notes + files + (query.hasSuffix("?") ? [item, actions[0]] : [actions[0], item])
        }
        return matching + notes + files + [actions[0]]
    }

    var body: some View {
        let items = items
        ZStack(alignment: .top) {
            Color.black.opacity(0.12).ignoresSafeArea().onTapGesture { close() }.accessibilityHidden(true)
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color(\.secondary))
                    TextField(tr("Search notes and commands"), text: $query).textFieldStyle(.plain).font(.system(size: 17)).focused($focused)
                        .onSubmit { run(items) }
                        .onKeyPress(.downArrow) { selected = min(selected + 1, items.count - 1); return .handled }
                        .onKeyPress(.escape) { close(); return .handled }
                        .onKeyPress(.upArrow) { selected = max(selected - 1, 0); return .handled }
                }
                .padding(.horizontal, 20).frame(height: 56)
                Color(\.line).frame(height: 1)
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 1) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                Button { selected = index; run(items) } label: { row(item, selected: index == selected) }.buttonStyle(.press).id(item.id)
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: selected) { if items.indices.contains(selected) { scroll.scrollTo(items[selected].id) } }
                }
                .frame(maxHeight: 400).fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 600)
            .background(Color(\.content).opacity(0.45), in: RoundedRectangle(cornerRadius: 22))
            .floating(in: RoundedRectangle(cornerRadius: 22))
            .padding(.top, 120)
        }
        .onExitCommand { close() }
        .task { focused = true }
        .task { await model.findTools() }
        .task(id: query) {
            let result = query.isEmpty ? [] : await model.search(query)
            if !Task.isCancelled { (found, selected) = (result, 0) }
        }
    }

    private func row(_ item: Item, selected: Bool) -> some View {
        HStack(spacing: 11) {
            if let tool = item.tool, tool.logo != nil { ToolLogo(tool: tool, size: 18) } else {
                Image(systemName: item.symbol).font(.system(size: 13)).frame(width: 18).foregroundStyle(Color(\.secondary))
            }
            Text(item.title).font(.system(size: 14)).lineLimit(1)
            Spacer()
            Text(item.detail).font(.system(size: 12)).foregroundStyle(Color(\.secondary)).lineLimit(1)
        }
        .padding(.horizontal, 12).frame(height: 38)
        .background(Color(\.text).opacity(selected ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 10)).contentShape(Rectangle())
    }

    private func close() {
        model.paletteOpen = false
        model.editor.focus()
    }

    private func run(_ items: [Item]) {
        guard items.indices.contains(selected) else { return }
        let item = items[selected]
        close()
        Task { await item.run() }
    }
}

struct TrashView: View {
    let model: AppModel
    @State private var selected: String?
    @State private var text = ""
    @State private var deleting: TrashItem?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text(tr("Trash")).font(.system(size: 30, weight: .bold)).tracking(-0.6).padding(.bottom, 14)
                if model.trash.isEmpty { EmptyState(symbol: "trash", title: tr("The Trash is empty"), detail: tr("Deleted notes wait here until you remove them for good.")).padding(.top, 60) }
                ForEach(model.trash, id: \.id) { item in
                    HStack(spacing: 8) {
                        Button { selected = selected == item.id ? nil : item.id } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(AppModel.title(of: item.originalPath)).font(.system(size: 15, weight: .medium))
                                Text(tr("Deleted \(Date(timeIntervalSince1970: Double(item.deletedAtMs) / 1000).formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Language.current.locale)))"))
                                    .font(.system(size: 12)).foregroundStyle(Color(\.secondary))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.press)
                        Button(tr("Restore")) { Task { await model.restore(item) } }.buttonStyle(MainButton(quiet: true))
                        IconButton(symbol: "trash.slash", label: tr("Delete Forever")) { deleting = item }
                    }
                    .frame(minHeight: 60).overlay(alignment: .top) { Color(\.line).frame(height: 1) }
                    if selected == item.id {
                        Text(text).font(.system(size: 14)).lineSpacing(5).textSelection(.enabled).lineLimit(30).padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading).background(Color(\.block), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            .frame(maxWidth: 580, alignment: .leading).padding(.horizontal, 44).padding(.top, 60).padding(.bottom, 40).frame(maxWidth: .infinity)
        }
        .background(PaneBackground(color: \.content, from: .window))
        .task(id: selected) {
            guard let item = model.trash.first(where: { $0.id == selected }), item.originalPath.hasSuffix(".md") else { return text = tr("Only notes have a preview.") }
            text = await model.trashText(item)
        }
        .confirmationDialog(tr("Delete forever?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { item in
            Button(tr("Delete Forever"), role: .destructive) { Task { await model.deleteForever(item) } }
        } message: { Text(tr("“\(AppModel.title(of: $0.originalPath))” will leave the Trash and cannot be restored.")) }
    }
}

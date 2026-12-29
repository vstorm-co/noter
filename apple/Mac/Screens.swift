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
            Item(id: "trash", title: tr("Trash"), detail: "", symbol: "trash") { model.place = .trash },
        ]
        if model.document != nil {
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
                if model.place == .today || model.place == .trash { model.place = .all }
                await model.show(note.path)
            }
        }
        if query.isEmpty { return notes + actions }
        let matching = actions.dropFirst().filter { $0.title.localizedStandardContains(query) }
        return matching + notes + [actions[0]]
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
                                Button { selected = index; run(items) } label: { row(item, selected: index == selected) }.buttonStyle(.plain).id(item.id)
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: selected) { if items.indices.contains(selected) { scroll.scrollTo(items[selected].id) } }
                }
                .frame(maxHeight: 400).fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 600)
            .background(Color(\.content).opacity(0.72), in: RoundedRectangle(cornerRadius: 22))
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

    private func close() { model.paletteOpen = false }

    private func run(_ items: [Item]) {
        guard items.indices.contains(selected) else { return }
        let item = items[selected]
        close()
        Task { await item.run() }
    }
}

struct TodayView: View {
    let model: AppModel
    static var today: String { Date.now.formatted(.iso8601.year().month().day().dateSeparator(.dash).timeZoneSeparator(.omitted)) }

    var body: some View {
        let today = Self.today
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr("Today")).font(.system(size: 30, weight: .bold)).tracking(-0.6)
                    Text(Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Language.current.locale))).font(.system(size: 15)).foregroundStyle(Color(\.secondary))
                }
                group(tr("Overdue"), model.tasks.filter { ($0.task.due ?? "") < today })
                group(tr("Today"), model.tasks.filter { $0.task.due == today })
                group(tr("Next 7 days"), model.tasks.filter { ($0.task.due ?? "") > today })
                if model.tasks.isEmpty {
                    Text(tr("No tasks with a date. Add one next to a checkbox, for example 📅 \(today).")).font(.system(size: 14)).foregroundStyle(Color(\.secondary))
                }
            }
            .frame(maxWidth: 580, alignment: .leading).padding(.horizontal, 44).padding(.top, 60).padding(.bottom, 40).frame(maxWidth: .infinity)
        }
        .background(PaneBackground(color: \.content, from: .window))
    }

    @ViewBuilder private func group(_ title: String, _ tasks: [DatedTask]) -> some View {
        if !tasks.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(\.secondary)).padding(.bottom, 6)
                ForEach(Array(tasks.enumerated()), id: \.offset) { _, item in
                    Button { Task { model.place = .all; await model.show(item.path) } } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.task.text).font(.system(size: 15.5)).multilineTextAlignment(.leading)
                                Text(item.title).font(.system(size: 13)).foregroundStyle(Color(\.secondary))
                            }
                            Spacer()
                            Text([item.task.due == Self.today ? nil : item.task.due, item.task.time].compactMap(\.self).joined(separator: ", "))
                                .font(.system(size: 13)).foregroundStyle(Color(\.accent)).monospacedDigit()
                        }
                        .frame(minHeight: 54).overlay(alignment: .top) { Color(\.line).frame(height: 1) }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(tr("Open note"))
                }
            }
        }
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
                if model.trash.isEmpty { Text(tr("The Trash is empty.")).font(.system(size: 14)).foregroundStyle(Color(\.secondary)) }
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
                        .buttonStyle(.plain)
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

struct SettingsView: View {
    let model: AppModel
    @AppStorage(Preference.glass) private var level = GlassLevel.buttons.rawValue
    @AppStorage(Preference.transparency) private var transparency = 0.7
    @AppStorage(Preference.appearance) private var appearance = "system"
    @AppStorage(Language.key) private var language = Language.en.rawValue
    @State private var languageChanged = false
    @Environment(\.accessibilityReduceTransparency) private var reduce
    @State private var address = ""

    var body: some View {
        Form {
            Section(tr("Appearance")) {
                Picker(tr("Language"), selection: $language) { ForEach(Language.allCases) { Text($0.name).tag($0.rawValue) } }
                    .onChange(of: language) { Language.current.apply(); languageChanged = true }
                if languageChanged { Text(tr("System menus change after Noter is opened again.")).foregroundStyle(.secondary) }
                Picker(tr("Theme"), selection: $appearance) {
                    Text(tr("Same as system")).tag("system")
                    Text(tr("Light")).tag("light")
                    Text(tr("Dark")).tag("dark")
                }
                Picker(tr("Glass"), selection: $level) { ForEach(GlassLevel.allCases) { Text($0.name).tag($0.rawValue) } }
                Slider(value: $transparency, in: 0...1) { Text(tr("Transparency")) }.disabled(level == 0)
                if reduce { Text(tr("The system is set to reduce transparency, so glass is off.")).foregroundStyle(.secondary) }
            }
            Section(tr("Sync with Git")) {
                if let git = model.git, git.connected {
                    LabeledContent(tr("Repository"), value: git.remote ?? tr("only on this Mac"))
                    LabeledContent(tr("Branch"), value: git.branch)
                    LabeledContent(tr("Changed files"), value: "\(git.changedFiles)")
                    Button(tr("Sync")) { Task { await model.sync() } }.disabled(model.syncing)
                } else {
                    TextField(tr("Repository address"), text: $address, prompt: Text("git@github.com:ja/notatki.git"))
                    Text(tr("Git on this Mac handles signing in. Noter stores no passwords. Notes go to the repository without encryption."))
                        .foregroundStyle(.secondary)
                    Button(tr("Connect")) { Task { await model.connectGit(address) } }.disabled(model.vault == nil || model.syncing)
                }
            }
        }
        .formStyle(.grouped).frame(width: 520).fixedSize(horizontal: false, vertical: true)
        .task { await model.updateGit() }
    }
}

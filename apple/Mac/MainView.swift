import NoterCore
import SwiftUI

struct MainView: View {
    @Bindable var model: AppModel
    @AppStorage("sidebar") private var sidebarWidth = 224.0
    @AppStorage(Preference.sidebarShown) private var sidebarShown = true
    @AppStorage("list") private var listWidth = 260.0
    @AppStorage("panel") private var panelWidth = 432.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if model.vault == nil {
                Welcome(model: model)
            } else {
                GeometryReader { window in panes(fit(window.size.width)) }
            }
        }
        .foregroundStyle(Color(\.text))
        .frame(minWidth: 800, minHeight: 560)
        .overlay {
            // It leaves at once: what was chosen in it should already be visible.
            ZStack { if model.paletteOpen { Palette(model: model).transition(.asymmetric(insertion: .opacity, removal: .identity)) } }
                .animation(.easeOut(duration: 0.12), value: model.paletteOpen)
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                ZStack(alignment: .bottom) { toast.transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity)) }
                    .animation(.smooth(duration: 0.24), value: model.message)
                PlaybackBar(model: model)
                RecordingBar(model: model)
            }
            .padding(.bottom, 24)
        }
        .recordingReminder(model)
        .ignoresSafeArea(edges: .top)
        .background(TallTitleBar())
    }

    private func fit(_ width: Double) -> PaneWidths {
        // Without the sidebar the window buttons take a part of the header of the list.
        PaneWidths.fit(width, sidebar: sidebarShown ? sidebarWidth : nil, list: model.place.hasList ? sidebarShown ? listWidth : max(listWidth, 300) : nil,
                       side: model.shownPanel != nil || model.noteBeside ? panelWidth : nil)
    }

    private func panes(_ widths: PaneWidths) -> some View {
        let buttonsWidth: CGFloat = widths.sidebar == nil ? 116 : 0
        return HStack(spacing: 0) {
            if let width = widths.sidebar {
                Sidebar(model: model).frame(width: width).transition(.move(edge: .leading))
                PaneDivider(width: $sidebarWidth, range: PaneWidths.sidebarRange, line: false)
            }
            if let width = widths.list {
                NoteList(model: model).frame(width: width).environment(\.windowButtons, buttonsWidth)
                PaneDivider(width: $listWidth, range: PaneWidths.listRange)
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
                .environment(\.windowButtons, widths.list == nil ? buttonsWidth : 0)
            if let panel = model.shownPanel {
                PaneDivider(width: $panelWidth, range: PaneWidths.sideRange, trailing: true)
                SidePanel(model: model, panel: panel).frame(width: widths.side.map { CGFloat($0) })
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if model.noteBeside {
                PaneDivider(width: $panelWidth, range: PaneWidths.sideRange, trailing: true)
                NoteView(model: model).frame(width: widths.side.map { CGFloat($0) })
                    .transition(model.growsFrom == nil ? .move(edge: .trailing).combined(with: .opacity) : .opacity)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: model.shownPanel)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: model.noteBeside)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: widths.sidebar == nil)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: widths.list == nil)
        .onChange(of: model.shownPanel) { model.editor.releaseTitle() }
        .overlay { if let card = model.growsFrom, !reduceMotion { GrowingCard(card: card, isOpen: model.noteBeside, width: widths.side ?? panelWidth) { model.growsFrom = nil } } }
        .overlay(alignment: .topLeading) { sidebarButton(widths) }
    }

    /// One button that travels between the corner of the sidebar and the window buttons.
    private func sidebarButton(_ widths: PaneWidths) -> some View {
        let label = widths.sidebar != nil ? tr("Hide sidebar") : tr("Show sidebar")
        return IconButton(symbol: "sidebar.left", label: "\(label) (⌃⌘S)") {
            // It is on, but what stands beside the note has taken its room.
            if sidebarShown, widths.sidebar == nil { (model.panel, model.noteBeside) = (nil, false) } else { sidebarShown.toggle() }
        }
        .padding(.leading, widths.sidebar.map { $0 - 50 } ?? 82).padding(.top, 9)
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: widths.sidebar == nil)
    }

    private var content: some View {
        ZStack {
            Group {
                switch model.place {
                case .today: TodayView(model: model)
                case .calendar: CalendarView(model: model)
                case .graph: GraphView(model: model)
                case .trash: TrashView(model: model)
                case .settings: SettingsView(model: model)
                case .board: BoardPane(model: model)
                default: if let file = model.openFile { FileView(model: model, file: file) } else { NoteView(model: model) }
                }
            }
            // Only the new screen fades in: two at once would show one text over the other.
            .transition(.asymmetric(insertion: .opacity, removal: .identity))
        }
        .animation(.easeOut(duration: 0.14), value: model.place)
    }

    @ViewBuilder private var toast: some View {
        if let message = model.message {
            HStack(spacing: 10) {
                Text(message).font(.system(size: 13)).lineLimit(3).textSelection(.enabled)
                if model.undo != nil { Button(tr("Undo"), action: model.takeBack).buttonStyle(.press).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(\.accent)) }
                IconButton(symbol: "xmark", label: tr("Close message")) { model.message = nil }
            }
            .padding(.leading, 18).padding(.trailing, 6).padding(.vertical, 5)
            .floating(in: RoundedRectangle(cornerRadius: 22))
            .frame(maxWidth: 560)
            .task(id: message) {
                try? await Task.sleep(for: .seconds(8))
                if !Task.isCancelled { model.message = nil }
            }
        }
    }
}

/// The surface of a card on its way to the note beside the board, and back. The text of both only fades.
private struct GrowingCard: View {
    let card: CGRect
    let isOpen: Bool
    let width: Double
    let onReturn: () -> Void
    @State private var grown = false
    @State private var visible = false

    var body: some View {
        GeometryReader { window in
            let panel = CGRect(x: window.size.width - width, y: 0, width: width, height: window.size.height)
            let frame = grown ? panel : card.offsetBy(dx: -window.frame(in: .global).minX, dy: -window.frame(in: .global).minY)
            RoundedRectangle(cornerRadius: grown ? 0 : 12, style: .continuous).fill(Color(\.content))
                .overlay(RoundedRectangle(cornerRadius: grown ? 0 : 12, style: .continuous).strokeBorder(Color(\.line)))
                .shadow(color: .black.opacity(grown ? 0 : 0.14), radius: 12, y: 4)
                .frame(width: max(frame.width, 1), height: max(frame.height, 1)).offset(x: frame.minX, y: frame.minY)
                .opacity(visible ? 1 : 0)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
        .task(id: isOpen) {
            guard isOpen != grown else { return }
            visible = true
            withAnimation(.smooth(duration: 0.28)) { grown = isOpen }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.16)) { visible = false }
            guard !isOpen else { return }
            try? await Task.sleep(for: .milliseconds(170))
            if !Task.isCancelled { onReturn() }
        }
    }
}

private struct PaneDivider: View {
    @Binding var width: Double
    let range: ClosedRange<Double>
    var trailing = false
    var line = true
    @State private var start: Double?
    @State private var hovered = false

    var body: some View {
        Color(\.line).opacity(line ? 1 : 0).frame(width: line ? 1 : 0).frame(maxHeight: .infinity)
            .overlay {
                Capsule().fill(Color(\.ring)).frame(width: 3, height: 40).opacity(hovered || start != nil ? 1 : 0)
                    .animation(.easeOut(duration: 0.15), value: hovered)
                Color.clear.frame(width: 9).contentShape(Rectangle())
                    .onHover { inside in
                        hovered = inside
                        inside ? NSCursor.resizeLeftRight.push() : NSCursor.pop()
                    }
                    .gesture(DragGesture(coordinateSpace: .global).onChanged { drag in
                        let from = start ?? width
                        start = from
                        width = min(max(from + drag.translation.width * (trailing ? -1 : 1), range.lowerBound), range.upperBound)
                    }.onEnded { _ in start = nil })
            }
            .zIndex(1)
    }
}

/// What to show, and do, where there is nothing yet.
struct EmptyState: View {
    let symbol: String
    let title: String
    var detail: String?
    var action: (name: String, run: () -> Void)?

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 28, weight: .light)).foregroundStyle(Color(\.ring)).padding(.bottom, 6).accessibilityHidden(true)
            Text(title).font(.system(size: 14.5, weight: .medium))
            if let detail { Text(detail).font(.system(size: 13)).foregroundStyle(Color(\.secondary)) }
            if let action { Button(action.name, action: action.run).buttonStyle(MainButton(quiet: true)).padding(.top, 10) }
        }
        .multilineTextAlignment(.center).frame(maxWidth: 320).frame(maxWidth: .infinity)
    }
}

private struct HoverSurface: ViewModifier {
    let selected: Bool
    @State private var hovered = false

    func body(content: Content) -> some View {
        content.background(Color(\.text).opacity(selected ? 0.08 : hovered ? 0.04 : 0), in: RoundedRectangle(cornerRadius: 10))
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: hovered)
            .animation(.easeOut(duration: 0.16), value: selected)
    }
}

extension View {
    /// The background of a row in a list, darker under the pointer and when chosen.
    func hoverSurface(selected: Bool) -> some View { modifier(HoverSurface(selected: selected)) }
}

struct MainButton: ButtonStyle {
    var quiet = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
            .padding(.horizontal, 16).frame(height: 34)
            .foregroundStyle(Color(quiet ? \.text : \.content))
            .background(Color(quiet ? \.selection : \.text), in: Capsule())
            .opacity(enabled ? configuration.isPressed ? 0.8 : 1 : 0.45)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
            .animation(configuration.isPressed ? .easeOut(duration: 0.06) : .spring(duration: 0.35, bounce: 0.35), value: configuration.isPressed)
    }
}

// MARK: Sidebar

private struct Sidebar: View {
    @Bindable var model: AppModel
    @State private var newFolder: String?
    @FocusState private var naming: Bool
    @AppStorage(Preference.hiddenParts) private var hidden = SidebarParts()

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    row(tr("Today"), "sun.max", .today, count: model.tasks.count { ($0.task.due ?? "") <= Day.iso() })
                    page(.calendar, .calendar)
                    row(tr("All Notes"), "doc.text", .all, count: model.allNotes.count)
                        .takesFiles(model, into: "")
                        .contextMenu {
                            Button(tr("Add Files…")) { model.place = .all; model.chooseFiles(for: "") }
                            TemplateMenu(model: model, folder: "")
                        }
                    page(.graph, .graph)
                    BoardsSection(model: model) { row($0.title, SidebarPart.boards.symbol, .board($0.path)) }
                    SidebarSection(part: .folders, add: (tr("New folder"), { newFolder = ""; naming = true })) { folders }
                    if !model.tags.isEmpty {
                        SidebarSection(part: .tags) {
                            ForEach(model.tags, id: \.tag) { row($0.tag, SidebarPart.tags.symbol, .tag($0.tag), count: Int($0.notes)) }
                        }
                    }
                }
                .padding(.horizontal, 10).padding(.top, 45).padding(.bottom, 12)
            }
            .scrollIndicators(.never)
            VStack(alignment: .leading, spacing: 1) {
                row(tr("Trash"), "trash", .trash, count: model.trash.count)
                row(tr("Settings"), "gearshape", .settings)
                footer
            }
            .padding(10)
        }
        .sidebarPanel()
    }

    /// A page that can be hidden like the sections below it.
    @ViewBuilder private func page(_ part: SidebarPart, _ place: AppModel.Place) -> some View {
        if !hidden[part] {
            row(part.name, part.symbol, place).contextMenu { Button(tr("Hide “\(part.name)”")) { hidden[part] = true } }
        }
    }

    @ViewBuilder private var folders: some View {
        ForEach(model.folders.filter { $0 != "attachments" }, id: \.self) { folder in
            row(AppModel.title(of: folder), SidebarPart.folders.symbol, .folder(folder), count: model.notes.count { !$0.board && $0.path.hasPrefix(folder + "/") } + model.files.count { $0.path.hasPrefix(folder + "/") }, depth: folder.count { $0 == "/" })
                .takesFiles(model, into: folder)
                .contextMenu {
                    Button(tr("New Note")) { model.place = .folder(folder); Task { await model.create() } }
                    Button(tr("Add Files…")) { model.place = .folder(folder); model.chooseFiles(for: folder) }
                    if folder != "templates" { TemplateMenu(model: model, folder: folder) }
                    Divider()
                    Button(tr("Show in Finder")) {
                        if let vault = model.vault { NSWorkspace.shared.activateFileViewerSelecting([vault.appending(path: folder)]) }
                    }
                }
        }
        if newFolder != nil {
            TextField(tr("Folder name"), text: Binding(get: { newFolder ?? "" }, set: { newFolder = $0 }))
                .textFieldStyle(.plain).font(.system(size: 13)).focused($naming)
                .padding(.horizontal, 10).frame(height: 28)
                .onSubmit { let name = newFolder ?? ""; newFolder = nil; Task { await model.createFolder(name) } }
                .onExitCommand { newFolder = nil }
        }
    }

    private func row(_ title: String, _ symbol: String, _ place: AppModel.Place, count: Int = 0, depth: Int = 0) -> some View {
        SidebarRow(title: title, symbol: symbol, count: count, depth: depth, selected: model.place == place) {
            if place == .settings { model.openSettings() } else { model.place = place }
        }
    }

    private var footer: some View {
        HStack(spacing: 0) {
            Button { model.openSettings() } label: {
                HStack(spacing: 8) {
                    AvatarView(size: 26, profile: .shared)
                    Text(Profile.shared.displayName).font(.system(size: 13)).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 4)
                }
                .padding(.leading, 5).frame(height: 36).contentShape(Rectangle())
            }
            .buttonStyle(.press).help(tr("Settings"))
            .accessibilityLabel(tr("Profile: \(Profile.shared.displayName)")).accessibilityHint(tr("Settings"))
            sync
        }
        .padding(.top, 6)
    }

    @ViewBuilder private var sync: some View {
        if model.syncs {
            let (git, devices) = (Int(model.git?.conflicts ?? 0), model.encrypted.conflicts)
            if git + devices > 0 {
                IconButton(symbol: "exclamationmark.triangle", label: tr("Conflicts: \(git + devices)")) { model.panel = git > 0 ? .sync : .devices }.foregroundStyle(Color(\.accent))
            } else if model.syncing || model.encrypted.syncing {
                ProgressView().controlSize(.small).frame(width: 34, height: 34).accessibilityLabel(tr("Syncing"))
            } else if let problem = model.encrypted.problem {
                IconButton(symbol: "exclamationmark.arrow.triangle.2.circlepath", label: problem) { model.openSettings(.sync) }.foregroundStyle(Color(\.secondary))
            } else {
                IconButton(symbol: "arrow.triangle.2.circlepath", label: tr("Sync")) { Task { await model.syncEverything() } }.foregroundStyle(Color(\.secondary))
            }
        } else {
            Image(systemName: "internaldrive").font(.system(size: 13)).foregroundStyle(Color(\.secondary)).frame(width: 34, height: 34)
                .help(tr("Only on this Mac")).accessibilityLabel(tr("Only on this Mac"))
        }
    }
}

/// Chooses what new notes in a folder start with.
private struct TemplateMenu: View {
    let model: AppModel
    let folder: String

    var body: some View {
        let chosen = model.folderTemplates.first { $0.folder == folder }?.template
        Menu(folder.isEmpty ? tr("Template for all new notes") : tr("Template for new notes")) {
            Picker(tr("Template"), selection: Binding(get: { chosen }, set: { template in Task { await model.setTemplate(template, of: folder) } })) {
                Text(tr("None")).tag(String?.none)
                ForEach(model.templates, id: \.path) { Text($0.title).tag(String?.some($0.path)) }
            }
            .pickerStyle(.inline).labelsHidden()
            Divider()
            Button(tr("New template…")) { Task { await model.createTemplate(for: folder) } }
        }
    }
}

private struct SidebarRow: View {
    let title: String
    let symbol: String
    let count: Int
    let depth: Int
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false
    @AppStorage(Preference.sidebarCounts) private var counts = true

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 13)).frame(width: 16).foregroundStyle(Color(selected ? \.text : \.secondary))
                Text(title).lineLimit(1)
                Spacer(minLength: 4)
                if counts, count > 0 { Text("\(count)").font(.system(size: 12)).foregroundStyle(Color(\.secondary)).monospacedDigit().contentTransition(.numericText()) }
            }
            .font(.system(size: 13.5, weight: selected ? .semibold : .regular))
            .padding(.leading, 9 + CGFloat(depth) * 14).padding(.trailing, 9).frame(height: 30)
            .background(Color(\.text).opacity(selected ? 0.12 : hovered ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.press)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.12), value: hovered)
        .animation(.easeOut(duration: 0.16), value: selected)
        .animation(.easeOut(duration: 0.12), value: count)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: List

private struct NoteList: View {
    @Bindable var model: AppModel
    @Environment(\.windowButtons) private var windowButtons
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Changes when a note is added, leaves or moves to the top.
    private struct Order: Equatable {
        let first: String?
        let notes: Int
        let files: Int
    }

    var body: some View {
        let (notes, files) = (model.visibleNotes, model.visibleFiles)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Spacer()
                HStack(spacing: -2) {
                    IconButton(symbol: "magnifyingglass", label: tr("Search (⌘K)")) { model.paletteOpen = true }
                    IconButton(symbol: "plus", label: tr("New note (⌘N)")) { Task { await model.create() } }
                }
            }
            .padding(.leading, max(22, windowButtons + 8)).padding(.trailing, 9).frame(height: 53)
            if notes.isEmpty, files.isEmpty {
                EmptyState(symbol: "doc.text", title: tr("No notes here yet."), detail: tr("You can also drop files here."), action: (tr("New Note"), { Task { await model.create() } }))
                    .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(notes, id: \.path, content: row)
                        if !files.isEmpty {
                            Text(tr("Files")).font(.system(size: 12, weight: .medium)).foregroundStyle(Color(\.secondary)).padding(.leading, 12).padding(.top, notes.isEmpty ? 0 : 14).padding(.bottom, 4)
                            ForEach(files, id: \.path) { FileRow(model: model, file: $0) }
                        }
                    }
                    .padding(.horizontal, 10).padding(.bottom, 12)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.26), value: Order(first: notes.first?.path, notes: notes.count, files: files.count))
                }
                // Another folder is another list: it begins at the top, without its rows flying in.
                .id(model.place)
            }
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .bottom) {
            if !model.selection.isEmpty { SelectionBar(model: model).padding(.bottom, 14).transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity)) }
        }
        .animation(.smooth(duration: 0.24), value: model.selection.isEmpty)
        .takesFiles(model, into: model.currentFolder)
        .background(PaneBackground(color: \.content, from: .window))
    }

    private var title: String {
        switch model.place {
        case .folder(let folder): AppModel.title(of: folder)
        case .tag(let tag): "#" + tag
        default: tr("All Notes")
        }
    }

    private func row(_ note: NoteSummary) -> some View {
        let selected = model.selection.isEmpty ? model.document?.path == note.path : model.selection.contains(note.path)
        return Button {
            let keys = NSEvent.modifierFlags
            Task { await model.choose(note.path, adding: keys.contains(.command), range: keys.contains(.shift)) }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(note.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    if note.pinned {
                        Spacer(minLength: 0)
                        Image(systemName: "pin.fill").font(.system(size: 9.5)).foregroundStyle(Color(\.secondary)).accessibilityLabel(tr("Pinned"))
                    }
                }
                HStack(spacing: 7) {
                    Text(note.changed).foregroundStyle(Color(\.secondary))
                    Text(model.preview(of: note)).foregroundStyle(Color(\.secondary)).lineLimit(1)
                }
                .font(.system(size: 12.5))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 11)
            .hoverSurface(selected: selected)
            .contentShape(Rectangle())
        }
        .buttonStyle(.press)
        .disabled(!note.readable)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .draggable(model.targets(of: note.path).joined(separator: "\n"))
        .contextMenu { if model.selection.contains(note.path) { several } else { actions(of: note) } }
    }

    @ViewBuilder private var several: some View {
        MoveItems(model: model, paths: model.selectedNotes)
        Divider()
        Button(tr("Move to Trash")) { let paths = model.selectedNotes; model.endSelection(); Task { await model.delete(paths) } }
    }

    private func actions(of note: NoteSummary) -> some View {
        Group {
            Button(note.pinned ? tr("Unpin") : tr("Pin to top")) { Task { await model.pin(note) } }
            MoveItems(model: model, paths: [note.path])
            ExportMenu(model: model, path: note.path)
            Button(tr("Copy link to note")) { Task { await model.copyAddress(of: note.path) } }
            Button(tr("Show in Finder")) {
                if let vault = model.vault { NSWorkspace.shared.activateFileViewerSelecting([vault.appending(path: note.path)]) }
            }
            Divider()
            Button(tr("Move to Trash")) { Task { await model.delete(note.path) } }
        }
    }
}

private struct MoveItems: View {
    let model: AppModel
    let paths: [String]
    var isIcon = false

    var body: some View {
        Menu {
            Button(tr("Main folder")) { move(to: "") }
            ForEach(model.folders, id: \.self) { folder in Button(folder) { move(to: folder) } }
        } label: {
            if isIcon { Image(systemName: "folder").font(.system(size: 14.5)).frame(width: 34, height: 34) } else { Text(tr("Move to")) }
        }
    }

    private func move(to folder: String) {
        model.endSelection()
        Task { await model.move(paths, to: folder) }
    }
}

/// What can be done with the chosen notes.
private struct SelectionBar: View {
    let model: AppModel
    @State private var tagging = false

    var body: some View {
        HStack(spacing: 0) {
            Text("\(model.selectedNotes.count)").font(.system(size: 13, weight: .semibold)).monospacedDigit().padding(.leading, 12).padding(.trailing, 4)
                .contentTransition(.numericText()).accessibilityLabel(tr("Chosen notes: \(model.selectedNotes.count)"))
            MoveItems(model: model, paths: model.selectedNotes, isIcon: true)
                .menuStyle(.button).buttonStyle(.icon).menuIndicator(.hidden).fixedSize().accessibilityLabel(tr("Move to"))
            IconButton(symbol: "tag", label: tr("Add a tag")) { tagging = true }
                .popover(isPresented: $tagging, arrowEdge: .top) {
                    TagField(known: model.tags.map(\.tag)) { tag in
                        tagging = false
                        let paths = model.selectedNotes
                        model.endSelection()
                        Task { await model.tag(paths, with: tag) }
                    }
                }
            IconButton(symbol: "trash", label: tr("Move to Trash")) {
                let paths = model.selectedNotes
                model.endSelection()
                Task { await model.delete(paths) }
            }
            IconButton(symbol: "xmark", label: tr("End selection")) { model.endSelection() }
        }
        .padding(3).floating()
        .onExitCommand { model.endSelection() }
    }
}

private struct TagField: View {
    let known: [String]
    let onPick: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    private var typed: String { text.trimmingCharacters(in: CharacterSet(charactersIn: "# ")) }

    var body: some View {
        let offered = known.filter { typed.isEmpty || $0.localizedStandardContains(typed) }.prefix(6)
        VStack(alignment: .leading, spacing: 2) {
            TextField(tr("Add a tag"), text: $text).textFieldStyle(.plain).font(.system(size: 13.5)).focused($focused)
                .onSubmit { if !typed.isEmpty { onPick(typed) } }.padding(.horizontal, 10).padding(.vertical, 7)
            ForEach(offered, id: \.self) { tag in
                Button { onPick(tag) } label: {
                    Text("#" + tag).font(.system(size: 13)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 5)
                        .hoverSurface(selected: false).contentShape(Rectangle())
                }
                .buttonStyle(.press)
            }
        }
        .padding(8).frame(width: 220).onAppear { focused = true }
    }
}

// MARK: Note

private struct NoteView: View {
    @Bindable var model: AppModel
    @Environment(\.windowButtons) private var windowButtons
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .top) {
            if let document = model.document {
                if let conflict = document.conflict {
                    ScrollView {
                        ConflictEditor(
                            title: tr("This note was changed in two places"),
                            detail: conflict.detail,
                            oursName: conflict.names.ours, theirsName: conflict.names.theirs, chunks: conflict.chunks
                        ) { text in Task { await model.resolveConflict(in: document, with: text) } }
                        .frame(maxWidth: 580).padding(.horizontal, 44).padding(.top, 76).padding(.bottom, 40)
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    EditorView(
                        document: document, proxy: model.editor,
                        onChange: { model.edited($0) },
                        onOpen: { target in Task { await model.open(target) } },
                        onAttach: { name, data in Task { await model.attach(name, data) } },
                        onFiles: { await model.attach($0) },
                        onRecord: { Task { await model.record(in: document.path) } },
                        picture: { model.picture($0, ready: $1) },
                        completions: { typed in
                            let names = model.notes.map(\.title)
                            return typed.isEmpty ? Array(names.prefix(12)) : Array(names.filter { $0.localizedStandardContains(typed) }.prefix(12))
                        },
                        header: { NoteHeader(model: model, document: document) },
                        footer: {
                            VStack(alignment: .leading, spacing: 24) {
                                Backlinks(model: model, document: document)
                                SimilarNotes(model: model, path: document.path)
                                if let length = document.length { Text(length).font(.system(size: 12.5)).foregroundStyle(Color(\.secondary)).monospacedDigit() }
                            }
                        }
                    )
                    // Only the edge of the window is soft: text has to stay visible under the glass buttons.
                    .mask(VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 10)
                        Color.black
                    })
                }
                FloatingGroups(joined: model.editor.readingDown) { toolbar }
                    .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: model.editor.readingDown)
            } else {
                EmptyState(symbol: "square.and.pencil", title: tr("Choose a note or create a new one."), action: (tr("New Note"), { Task { await model.create() } }))
                    .frame(maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PaneBackground(color: \.content, from: .window))
    }

    private var toolbar: some View {
        HStack(spacing: model.editor.readingDown ? 0 : 8) {
            if model.noteBeside {
                HStack(spacing: 0) {
                    IconButton(symbol: "xmark", label: tr("Close note")) { model.noteBeside = false }
                    IconButton(symbol: "arrow.up.left.and.arrow.down.right", label: tr("Show on its own")) { model.place = .all }
                }
                .padding(3).floating()
            }
            if !model.changes.isEmpty && model.panel != .changes {
                Button { model.panel = .changes } label: {
                    Text(tr("Changed notes: \(model.changes.count)")).font(.system(size: 13, weight: .medium)).padding(.horizontal, 16).frame(height: 40)
                }
                .buttonStyle(.press).floating()
            }
            Spacer()
            HStack(spacing: 0) {
                IconButton(symbol: "checklist", label: tr("Checkbox (⌘L)")) { model.editor.toggleCheckbox() }
                Menu {
                    Button(tr("Bold")) { model.editor.wrap("**") }
                    Button(tr("Italic")) { model.editor.wrap("*") }
                    Button(tr("Highlight")) { model.editor.wrap("==") }
                    Button(tr("Code")) { model.editor.wrap("`") }
                } label: { Image(systemName: "textformat").font(.system(size: 14.5)).frame(width: 34, height: 34) }
                    .menuStyle(.button).buttonStyle(.icon).menuIndicator(.hidden).accessibilityLabel(tr("Formatting"))
            }
            .padding(3).floating()
            HStack(spacing: 0) {
                IconButton(symbol: model.recorder.isActive ? "mic.fill" : "mic", label: tr("Record into this note"), active: model.recorder.isActive) {
                    if let path = model.document?.path { Task { await model.record(in: path) } }
                }
                .disabled(model.recorder.isActive)
                if model.showsNote { IconButton(symbol: "list.bullet.indent", label: tr("Outline"), active: model.panel == .outline) { toggle(.outline) } }
                IconButton(symbol: "clock.arrow.circlepath", label: tr("Version history"), active: model.panel == .history) { toggle(.history) }
                IconButton(symbol: "terminal", label: "Terminal", active: model.panel == .terminal) {
                    if model.panel == .terminal { model.panel = nil } else { Task { await model.openTerminalPanel() } }
                }
                Menu {
                    Button(tr("Add property")) { model.addingProperty = true }
                    Button(tr("Show connections")) { model.showConnections() }
                    if let path = model.document?.path { Button(tr("Copy link to note")) { Task { await model.copyAddress(of: path) } } }
                    Button(tr("Attach Files…")) { model.editor.chooseFiles() }
                    if let path = model.document?.path { ExportMenu(model: model, path: path) }
                    ForEach(model.recordingsToTranscribe, id: \.self) { name in
                        Button(tr("Transcribe “\(name.replacing(".m4a", with: ""))”")) { if let note = model.document?.path { Task { await model.transcribe(name, in: note) } } }
                    }
                    Button(tr("Show in Finder")) {
                        if let vault = model.vault, let path = model.document?.path {
                            NSWorkspace.shared.activateFileViewerSelecting([vault.appending(path: path)])
                        }
                    }
                    Divider()
                    Button(tr("Move to Trash")) { if let path = model.document?.path { Task { await model.delete(path) } } }
                } label: { Image(systemName: "ellipsis").font(.system(size: 14.5)).frame(width: 34, height: 34) }
                    .menuStyle(.button).buttonStyle(.icon).menuIndicator(.hidden).accessibilityLabel(tr("More"))
            }
            .padding(3).floating()
        }
        .padding(.leading, 10 + windowButtons).padding(.trailing, 10).padding(.top, 6)
    }

    private func toggle(_ panel: AppModel.Panel) { model.panel = model.panel == panel ? nil : panel }
}

struct ExportMenu: View {
    let model: AppModel
    let path: String

    var body: some View {
        Menu(tr("Export")) {
            Button("PDF…") { Task { await model.export(path, as: .pdf) } }
            Button("Markdown (.md)…") { Task { await model.export(path, as: .markdown) } }
            Button(tr("Markdown with files…")) { Task { await model.export(path, as: .folder) } }
        }
    }
}

private struct NoteHeader: View {
    let model: AppModel
    let document: Document
    @State private var title = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField(tr("Title"), text: $title, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 30, weight: .bold)).tracking(-0.6).focused($focused)
                .onSubmit { commit(); model.editor.focus() }
                .onChange(of: title) { if title.contains("\n") { title = title.replacing("\n", with: ""); commit(); model.editor.focus() } }
                .onChange(of: focused) { if !focused { commit() } }
            PropertiesView(model: model, document: document)
        }
        .foregroundStyle(Color(\.text))
        .onAppear { title = document.title }
        .onChange(of: document.path) { title = document.title }
    }

    private func commit() {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != document.title else { title = document.title; return }
        Task { await model.rename(to: name); title = document.title }
    }
}

private struct Backlinks: View {
    let model: AppModel
    let document: Document
    private var links: [Backlink] { document.info?.backlinks ?? [] }

    var body: some View {
        if !links.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Color(\.line).frame(height: 1).padding(.bottom, 12)
                Text(tr("Linked from")).font(.system(size: 14, weight: .semibold)).padding(.bottom, 4)
                ForEach(Array(links.enumerated()), id: \.offset) { _, link in
                    Button { Task { await model.show(link.path) } } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(link.title).font(.system(size: 14.5, weight: .medium)).foregroundStyle(Color(\.accent))
                            Text(link.sentence).font(.system(size: 13.5)).lineSpacing(3).foregroundStyle(Color(\.secondary)).lineLimit(2)
                        }
                        .padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.press)
                }
            }
        }
    }
}

/// Notes about the same things. They stay as they were while the user writes, so nothing moves under the text.
private struct SimilarNotes: View {
    let model: AppModel
    let path: String
    @AppStorage(Preference.similarNotes) private var isOn = true
    @State private var notes: [NoteSummary] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isOn, !notes.isEmpty {
                Color(\.line).frame(height: 1).padding(.bottom, 12)
                Text(tr("Similar notes")).font(.system(size: 14, weight: .semibold)).padding(.bottom, 4)
                ForEach(notes, id: \.path) { note in
                    HStack(spacing: 8) {
                        Button { Task { await model.show(note.path) } } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(note.title).font(.system(size: 14.5, weight: .medium))
                                Text(note.preview).font(.system(size: 13.5)).foregroundStyle(Color(\.secondary)).lineLimit(1)
                            }
                            .padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.press)
                        IconButton(symbol: "link.badge.plus", label: tr("Insert a link at the cursor")) {
                            model.editor.insert("[[\(note.title)]]")
                            notes.removeAll { $0.path == note.path }
                        }
                        .foregroundStyle(Color(\.secondary))
                    }
                }
            }
        }
        .task(id: isOn ? path : nil) {
            let (path, isOn) = (path, isOn)
            let found = isOn ? (try? await model.run { try $0.similarNotes(path: path, limit: 4) }) ?? [] : []
            if !Task.isCancelled { notes = found }
        }
    }
}

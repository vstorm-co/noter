import NoterCore
import SwiftUI

struct SidePanel: View {
    let model: AppModel
    let panel: AppModel.Panel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(.system(size: 14, weight: .semibold))
                Spacer()
                IconButton(symbol: "xmark", label: tr("Close panel")) { model.panel = nil }.padding(3).floating()
            }
            .padding(.leading, 20).padding(.trailing, 10).frame(height: 52)
            switch panel {
            case .outline: OutlinePanel(model: model)
            case .history: HistoryPanel(model: model).id(model.document?.path)
            case .terminal: TerminalPanel(model: model)
            case .changes: ChangesPanel(model: model)
            case .sync: GitConflictsPanel(model: model)
            case .devices: DeviceConflictsPanel(model: model)
            }
        }
        // Two panels fading into each other would show their texts one over the other.
        .transaction(value: panel) { $0.animation = nil }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PaneBackground(color: \.panel, from: .window))
    }

    private var title: String {
        switch panel {
        case .outline: tr("Outline")
        case .history: tr("Version history")
        case .terminal: "Terminal"
        case .changes: tr("Changes since the terminal opened")
        case .sync, .devices: tr("Sync conflicts")
        }
    }
}

/// The headings of the note. They follow the text while it is written and show where the reader is.
private struct OutlinePanel: View {
    let model: AppModel
    private var editor: EditorProxy { model.editor }

    var body: some View {
        Group {
            if editor.headings.isEmpty {
                EmptyState(symbol: "list.bullet.indent", title: tr("No headings yet"), detail: tr("A line that starts with # becomes a heading and shows up here.")).frame(maxHeight: .infinity)
            } else {
                let top = editor.headings.map(\.level).min() ?? 1
                ScrollViewReader { list in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(editor.headings) { heading in
                                Button { editor.show(heading) } label: {
                                    Text(heading.title).font(.system(size: 13.5, weight: heading.level == top ? .medium : .regular)).lineLimit(2)
                                        .foregroundStyle(Color(editor.current == heading.id || heading.level == top ? \.text : \.secondary))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.leading, 12 + CGFloat(min(heading.level - top, 4)) * 14).padding(.trailing, 10).padding(.vertical, 7)
                                        .hoverSurface(selected: editor.current == heading.id).contentShape(Rectangle())
                                }
                                .buttonStyle(.press).accessibilityAddTraits(editor.current == heading.id ? .isSelected : [])
                            }
                        }
                        .padding(.horizontal, 10).padding(.bottom, 12)
                    }
                    .onChange(of: editor.current) { if let current = editor.current { list.scrollTo(current) } }
                }
            }
        }
        .task(id: model.document?.body) {
            editor.showsOutline = true
            // The editor shows a note a moment after it was opened, and writing should not wait for this.
            try? await Task.sleep(for: .milliseconds(editor.headings.isEmpty ? 50 : 250))
            if !Task.isCancelled { editor.readHeadings() }
        }
        .onDisappear { editor.showsOutline = false }
    }
}

struct DiffView: View {
    let lines: [DiffLine]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(DiffRow.folded(lines).enumerated()), id: \.offset) { _, row in
                switch row {
                case .gap(let count):
                    HStack(spacing: 8) {
                        Image(systemName: "ellipsis").frame(width: 12)
                        Text(tr("Unchanged lines: \(count)"))
                    }
                    .font(.system(size: 11.5)).foregroundStyle(Color(\.secondary)).padding(.horizontal, 10).frame(height: 28)
                    .frame(maxWidth: .infinity, alignment: .leading).background(Color(\.text).opacity(0.03))
                case .line(let line):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(line.kind == .added ? "+" : line.kind == .removed ? "−" : " ").font(.system(size: 12, weight: .semibold, design: .monospaced)).frame(width: 12)
                            .foregroundStyle(Color(line.kind == .added ? \.accent : \.secondary))
                            .accessibilityLabel(line.kind == .added ? tr("Added") : line.kind == .removed ? tr("Removed") : tr("Unchanged"))
                        Text(line.text.isEmpty ? " " : line.text).strikethrough(line.kind == .removed, color: Color(\.secondary).opacity(0.6))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 13)).lineSpacing(3).padding(.horizontal, 10).padding(.vertical, 4)
                    .foregroundStyle(Color(line.kind == .added ? \.text : \.secondary))
                    .background(line.kind == .same ? .clear : Color(line.kind == .added ? \.added : \.removed))
                }
            }
        }
        .textSelection(.enabled)
        .background(Color(\.content)).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(\.line)))
    }
}

/// The versions on a line of time. The chosen one opens in place and shows what has changed since.
private struct HistoryPanel: View {
    let model: AppModel
    @State private var versions: [Version]?
    @State private var selected: Int64?
    /// Which version the lines belong to.
    @State private var compared: (id: Int64, lines: [DiffLine])?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var smooth: Animation? { reduceMotion ? nil : .smooth(duration: 0.26) }

    var body: some View {
        ScrollView {
            if let versions, versions.isEmpty {
                EmptyState(symbol: "clock.arrow.circlepath", title: tr("No earlier versions yet"), detail: tr("Earlier versions appear after the first change to this note.")).padding(.top, 60)
            } else if let versions {
                LazyVStack(alignment: .leading, spacing: 0) {
                    moment(isFirst: true, isLast: false, dot: \.accent) { Text(tr("Now")).font(.system(size: 13.5, weight: .semibold)).frame(height: 36) }
                    ForEach(Array(versions.enumerated()), id: \.element.id) { index, version in
                        if index == 0 || versions[index - 1].day != version.day { dayName(version.day) }
                        moment(isFirst: false, isLast: index == versions.count - 1, dot: selected == version.id ? \.accent : \.ring) { row(version) }
                    }
                }
                .padding(.leading, 14).padding(.trailing, 16).padding(.bottom, 24)
            }
        }
        .task(id: model.notes) { await load() }
        .task(id: selected) { await compare() }
    }

    /// A point on the line and what happened there.
    private func moment(isFirst: Bool, isLast: Bool, dot: KeyPath<Theme.Type, NSColor>, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Circle().fill(Color(dot)).frame(width: 8, height: 8).frame(width: 20, height: 36)
                .background { Circle().fill(Color(\.panel)).frame(width: 14, height: 14) }
                .frame(maxHeight: .infinity, alignment: .top)
                .background(alignment: .top) { rail.padding(.top, isFirst ? 18 : 0).frame(maxHeight: isLast ? 18 : .infinity) }
            content()
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var rail: some View { Color(\.line).frame(width: 1.5) }

    private func dayName(_ day: Date) -> some View {
        HStack(spacing: 8) {
            rail.frame(width: 20)
            Text(Self.name(of: day)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color(\.secondary)).padding(.leading, 8).padding(.top, 10).accessibilityAddTraits(.isHeader)
        }
        .frame(height: 34)
    }

    private func row(_ version: Version) -> some View {
        let open = selected == version.id
        return VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(smooth) { selected = open ? nil : version.id } } label: {
                HStack(spacing: 8) {
                    Text(version.hour).font(.system(size: 13.5, weight: open ? .semibold : .medium)).monospacedDigit()
                    Text(version.reason.name).font(.system(size: 12.5)).foregroundStyle(Color(\.secondary)).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .bold)).foregroundStyle(Color(\.secondary)).rotationEffect(.degrees(open ? 90 : 0))
                }
                .padding(.horizontal, 10).frame(height: 36).hoverSurface(selected: open).contentShape(Rectangle())
            }
            .buttonStyle(.press).accessibilityAddTraits(open ? .isSelected : [])
            if open {
                VStack(alignment: .leading, spacing: 10) {
                    if let compared, compared.id == version.id { comparison(compared.lines, with: version) }
                }
                .padding(.top, 8).padding(.bottom, 14).transition(.opacity)
            }
        }
    }

    @ViewBuilder private func comparison(_ lines: [DiffLine], with version: Version) -> some View {
        let (added, removed) = (lines.count { $0.kind == .added }, lines.count { $0.kind == .removed })
        if added + removed == 0 {
            Text(tr("The same as now")).font(.system(size: 13)).foregroundStyle(Color(\.secondary)).padding(.leading, 10)
        } else {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr("What changed since this version")).font(.system(size: 12)).foregroundStyle(Color(\.secondary))
                    HStack(spacing: 8) {
                        Text("+\(added)").foregroundStyle(Color(\.accent))
                        Text("−\(removed)").foregroundStyle(Color(\.secondary))
                    }
                    .font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
                }
                Spacer(minLength: 0)
                Button(tr("Restore")) { Task { await model.restore(version: version.id); await load() } }.buttonStyle(MainButton()).fixedSize()
            }
            .padding(.leading, 10)
            DiffView(lines: lines)
        }
    }

    private static func name(of day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return tr("Today") }
        if calendar.isDateInYesterday(day) { return tr("Yesterday") }
        let style = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide).locale(Language.current.locale)
        return day.formatted(calendar.isDate(day, equalTo: .now, toGranularity: .year) ? style : style.year()).capitalizedFirst
    }

    private func load() async {
        let found = await model.versions()
        guard !Task.isCancelled else { return }
        let isNew = versions == nil
        withAnimation(isNew ? nil : smooth) {
            versions = found
            if isNew || selected != nil && !found.contains(where: { $0.id == selected }) { selected = found.first?.id }
        }
        await compare()
    }

    private func compare() async {
        guard let selected else { return }
        let found = await model.diff(version: selected)
        if !Task.isCancelled { withAnimation(smooth) { compared = (selected, found) } }
    }
}

private struct TerminalPanel: View {
    @Bindable var model: AppModel

    var body: some View {
        if let session = model.terminals.first(where: { $0.id == model.terminal }) {
            HStack(spacing: 4) {
                ForEach(model.terminals) { item in
                    let selected = item.id == session.id
                    HStack(spacing: 4) {
                        Button { model.terminal = item.id } label: {
                            HStack(spacing: 7) { ToolLogo(tool: item.tool, size: 16); Text(item.tool.name).lineLimit(1) }
                        }
                        .buttonStyle(.press)
                        if selected {
                            Button { model.close(item) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                                .buttonStyle(.press).foregroundStyle(Color(\.secondary)).accessibilityLabel(tr("Close \(item.tool.name)"))
                        }
                    }
                    .font(.system(size: 13, weight: selected ? .medium : .regular))
                    .padding(.horizontal, 12).frame(height: 30)
                    .background(Color(\.text).opacity(selected ? 0.09 : 0), in: Capsule())
                }
                IconButton(symbol: "plus", label: tr("Open another tool")) { model.terminal = nil }
            }
            .padding(.horizontal, 14).padding(.bottom, 8)
            TerminalScreen(session: session).id(session.id).padding(.leading, 18).padding(.trailing, 6).padding(.bottom, 8)
                .overlay(alignment: .bottom) {
                    if !session.running {
                        Text(tr("The tool has finished.")).font(.system(size: 13)).padding(.horizontal, 16).frame(height: 36).floating().padding(.bottom, 20)
                    }
                }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Text(tr("Found on this Mac")).font(.system(size: 20, weight: .bold)).tracking(-0.36).padding(.top, 14)
                Text(tr("They start in the folder of this note but can reach outside it. You can review and undo what they change in notes."))
                    .font(.system(size: 14)).lineSpacing(4).foregroundStyle(Color(\.secondary)).padding(.top, 4).padding(.bottom, 14)
                if let tools = model.tools {
                    ForEach(tools) { tool in
                        Color(\.line).frame(height: 1)
                        HStack(spacing: 13) {
                            ToolLogo(tool: tool, size: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tool.name).font(.system(size: 15, weight: .semibold))
                                Text(tool.command).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Color(\.secondary))
                            }
                            Spacer()
                            Button(tr("Open")) { Task { await model.start(tool) } }.buttonStyle(MainButton(quiet: tool != tools.first))
                                .accessibilityLabel(tr("Open \(tool.name)"))
                        }
                        .frame(height: 62)
                    }
                    if !model.terminals.isEmpty {
                        Button(tr("Back to open ones")) { model.terminal = model.terminals.last?.id }.buttonStyle(MainButton(quiet: true)).padding(.top, 14)
                    }
                } else {
                    ProgressView(tr("Looking for tools")).controlSize(.small).font(.system(size: 13))
                }
            }
            .padding(.horizontal, 20)
        }
    }
}

private struct ChangesPanel: View {
    let model: AppModel
    @State private var selected: String?
    @State private var lines: [DiffLine] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.changes.isEmpty {
                Text(tr("Nothing to review.")).font(.system(size: 13)).foregroundStyle(Color(\.secondary)).padding(.horizontal, 20)
            } else {
                Text(tr("The list also includes what was changed outside the terminal in that time."))
                    .font(.system(size: 12)).foregroundStyle(Color(\.secondary)).padding(.horizontal, 20).padding(.bottom, 8)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(model.changes, id: \.path) { change in
                            HStack {
                                Button { withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) { selected = selected == change.path ? nil : change.path } } label: {
                                    HStack {
                                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).rotationEffect(.degrees(selected == change.path ? 90 : 0)).frame(width: 12)
                                        Text(AppModel.title(of: change.path)).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                                        Text(Self.detail(change)).font(.system(size: 12)).foregroundStyle(Color(\.secondary))
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.press)
                                Button(tr("Undo")) { Task { await model.undo(change: change.path) } }.buttonStyle(MainButton(quiet: true))
                                    .accessibilityLabel(tr("Undo changes in \(AppModel.title(of: change.path))"))
                            }
                            .padding(.horizontal, 10).frame(height: 44)
                            if selected == change.path { DiffView(lines: lines).padding(.bottom, 10).transition(.opacity) }
                        }
                    }
                    .padding(.horizontal, 10)
                }
                Button(tr("Keep All")) { Task { await model.acceptChanges() } }.buttonStyle(MainButton()).padding(20)
            }
        }
        .task(id: "\(selected ?? "")|\(model.changes.hashValue)") {
            guard let selected else { return }
            let found = await model.diff(change: selected)
            if !Task.isCancelled { lines = found }
        }
    }

    private static func detail(_ change: NoteChange) -> String {
        switch change.kind {
        case .added: tr("new")
        case .deleted: tr("deleted")
        case .edited: "+\(change.addedLines) −\(change.removedLines)"
        }
    }
}

/// Lets the user pick a side for every place that changed twice.
struct ConflictEditor: View {
    let title: String
    let detail: String
    let oursName: String
    let theirsName: String
    let chunks: [MergeChunk]
    let onFinish: (String) -> Void

    @State private var choices: [Int: SaveConflict.Choice] = [:]

    private var open: Int { chunks.indices.count { isConflict(chunks[$0]) && choices[$0] == nil } }

    private func isConflict(_ chunk: MergeChunk) -> Bool { if case .conflict = chunk { true } else { false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.system(size: 19, weight: .semibold))
            Text(detail).font(.system(size: 13)).foregroundStyle(Color(\.secondary))
            ForEach(chunks.indices, id: \.self) { index in
                switch chunks[index] {
                case .agreed(let text):
                    Text(text.split(separator: "\n", omittingEmptySubsequences: false).suffix(3).joined(separator: "\n"))
                        .font(.system(size: 14)).lineSpacing(4).foregroundStyle(Color(\.secondary)).lineLimit(3)
                case .conflict(_, let ours, let theirs):
                    VStack(spacing: 6) {
                        option(oursName, ours, index, .ours)
                        option(theirsName, theirs, index, .theirs)
                        Button(tr("Keep Both")) { choices[index] = .both }
                            .buttonStyle(MainButton(quiet: choices[index] != .both)).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            HStack {
                Button(tr("Save")) { onFinish(SaveConflict.text(chunks, choices)) }.buttonStyle(MainButton()).disabled(open > 0)
                if open > 0 { Text(tr("Left to choose: \(open)")).font(.system(size: 13)).foregroundStyle(Color(\.secondary)) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func option(_ name: String, _ text: String, _ index: Int, _ choice: SaveConflict.Choice) -> some View {
        let selected = choices[index] == choice || choices[index] == .both
        return Button { choices[index] = choice } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(Color(selected ? \.accent : \.secondary))
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.system(size: 12, weight: .medium)).foregroundStyle(Color(\.secondary))
                    Text(text.isEmpty ? tr("deleted text") : text).font(.system(size: 15)).lineSpacing(5).multilineTextAlignment(.leading)
                        .foregroundStyle(Color(text.isEmpty ? \.secondary : \.text))
                }
                Spacer(minLength: 0)
            }
            .padding(16).background(Color(selected ? \.added : \.block), in: RoundedRectangle(cornerRadius: 10)).contentShape(Rectangle())
            .animation(.easeOut(duration: 0.16), value: selected)
        }
        .buttonStyle(.press).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Notes changed in the same lines on two devices. The other notes go on syncing.
private struct DeviceConflictsPanel: View {
    let model: AppModel
    @State private var conflicts: [GitConflict]?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let conflict = conflicts?.first {
                    Text(tr("Files to resolve: \(conflicts?.count ?? 0)")).font(.system(size: 13)).foregroundStyle(Color(\.secondary))
                    ConflictEditor(title: AppModel.title(of: conflict.path), detail: tr("Choose what stays in each place."),
                                   oursName: tr("From this Mac"), theirsName: tr("From another device"), chunks: conflict.chunks) { text in
                        Task { await model.encrypted.resolve(conflict.path, with: text); await load() }
                    }
                    .id(conflict.path)
                } else if conflicts != nil {
                    Text(tr("All conflicts are resolved.")).font(.system(size: 14))
                    Button(tr("Sync")) { Task { model.panel = nil; await model.encrypted.sync() } }.buttonStyle(MainButton())
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 24).frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: model.encrypted.conflicts) { await load() }
    }

    private func load() async { conflicts = await model.encrypted.waitingConflicts() }
}

private struct GitConflictsPanel: View {
    let model: AppModel
    @State private var conflicts: [GitConflict]?
    @State private var confirmAbort = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let conflict = conflicts?.first {
                    Text(tr("Files to resolve: \(conflicts?.count ?? 0)")).font(.system(size: 13)).foregroundStyle(Color(\.secondary))
                    if conflict.chunks.isEmpty {
                        Text(AppModel.title(of: conflict.path)).font(.system(size: 19, weight: .semibold))
                        Text(explanation(conflict)).font(.system(size: 13)).foregroundStyle(Color(\.secondary))
                        HStack {
                            Button(conflict.ours == nil && conflict.theirs != nil ? tr("Delete") : tr("Version from this Mac")) { resolve(conflict, .ours) }.buttonStyle(MainButton(quiet: true))
                            Button(conflict.theirs == nil && conflict.ours != nil ? tr("Delete") : tr("Version from the repository")) { resolve(conflict, .theirs) }.buttonStyle(MainButton(quiet: true))
                        }
                    } else {
                        ConflictEditor(title: "\(AppModel.title(of: conflict.path))", detail: tr("Choose what stays in each place."),
                                       oursName: tr("From this Mac"), theirsName: tr("From the repository"), chunks: conflict.chunks) { text in
                            Task { await model.resolveGit(conflict.path, with: text); await load() }
                        }
                        .id(conflict.path)
                    }
                    Button(tr("Stop Syncing")) { confirmAbort = true }.buttonStyle(MainButton(quiet: true))
                        .confirmationDialog(tr("Stop syncing?"), isPresented: $confirmAbort) {
                            Button(tr("Stop")) { Task { await model.abortGit(); await load() } }
                        } message: { Text(tr("The choices made in this merge will be lost. Notes go back to the version from this Mac.")) }
                } else if conflicts != nil {
                    Text(tr("All conflicts are resolved.")).font(.system(size: 14))
                    Button(tr("Finish Syncing")) { Task { await model.sync(); model.panel = model.git?.conflicts == 0 ? nil : .sync } }
                        .buttonStyle(MainButton()).disabled(model.syncing)
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 24).frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await load() }
    }

    private func load() async { conflicts = await model.gitConflicts() }

    private func resolve(_ conflict: GitConflict, _ side: Side) {
        Task { await model.resolveGit(conflict.path, with: side); await load() }
    }

    private func explanation(_ conflict: GitConflict) -> String {
        switch (conflict.ours, conflict.theirs) {
        case (nil, .some): tr("The note was deleted on this Mac and changed in the repository.")
        case (.some, nil): tr("The note was changed on this Mac and deleted in the repository.")
        default: tr("This file cannot be merged line by line.")
        }
    }
}

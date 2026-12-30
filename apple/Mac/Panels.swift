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
            case .history: HistoryPanel(model: model).id(model.document?.path)
            case .terminal: TerminalPanel(model: model)
            case .changes: ChangesPanel(model: model)
            case .sync: GitConflictsPanel(model: model)
            }
        }
        // Two panels fading into each other would show their texts one over the other.
        .transaction(value: panel) { $0.animation = nil }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PaneBackground(color: \.panel, from: .window))
    }

    private var title: String {
        switch panel {
        case .history: tr("Version history")
        case .terminal: "Terminal"
        case .changes: tr("Changes since the terminal opened")
        case .sync: tr("Sync conflicts")
        }
    }
}

struct DiffView: View {
    let lines: [DiffLine]

    private enum Row { case line(DiffLine), gap(Int) }

    /// Long unchanged parts are folded: only two lines around each change stay.
    private var rows: [Row] {
        var near = Set<Int>()
        for (index, line) in lines.enumerated() where line.kind != .same { near.formUnion(index - 2...index + 2) }
        var (result, skipped) = ([Row](), 0)
        for (index, line) in lines.enumerated() {
            if near.contains(index) {
                if skipped > 0 { result.append(.gap(skipped)); skipped = 0 }
                result.append(.line(line))
            } else {
                skipped += 1
            }
        }
        return skipped > 0 && !result.isEmpty ? result + [.gap(skipped)] : result
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                switch row {
                case .gap(let count):
                    Text(tr("Unchanged lines: \(count)")).font(.system(size: 11.5)).foregroundStyle(Color(\.secondary)).padding(.horizontal, 10).padding(.vertical, 6)
                case .line(let line):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(line.kind == .added ? "+" : line.kind == .removed ? "−" : " ").monospaced().accessibilityLabel(
                            line.kind == .added ? tr("Added") : line.kind == .removed ? tr("Removed") : tr("Unchanged"))
                        Text(line.text.isEmpty ? " " : line.text).strikethrough(line.kind == .removed)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 14)).lineSpacing(4).padding(.horizontal, 10).padding(.vertical, 5)
                    .foregroundStyle(Color(line.kind == .added ? \.text : \.secondary))
                    .background(line.kind == .same ? .clear : Color(line.kind == .added ? \.added : \.removed))
                }
            }
        }
        .textSelection(.enabled)
    }
}

private struct HistoryPanel: View {
    let model: AppModel
    @State private var versions: [Version] = []
    @State private var selected: Int64?
    @State private var lines: [DiffLine] = []

    var body: some View {
        Group {
            if versions.isEmpty {
                Text(tr("Earlier versions appear after the first change to this note."))
                    .font(.system(size: 13)).foregroundStyle(Color(\.secondary)).padding(.horizontal, 20)
            } else {
                VStack(spacing: 0) {
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(versions, id: \.id) { version in
                                Button { selected = version.id } label: {
                                    HStack {
                                        Text(Date(timeIntervalSince1970: Double(version.savedAtMs) / 1000).formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Language.current.locale)))
                                        Spacer()
                                        Text(Self.reason(version.reason)).foregroundStyle(Color(\.secondary))
                                    }
                                    .font(.system(size: 13.5)).padding(.horizontal, 10).frame(height: 38)
                                    .background(Color(\.text).opacity(selected == version.id ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).accessibilityAddTraits(selected == version.id ? .isSelected : [])
                            }
                        }
                        .padding(.horizontal, 10)
                    }
                    .frame(maxHeight: 240)
                    Color(\.line).frame(height: 1).padding(.top, 8)
                    if let selected {
                        HStack {
                            Text(tr("What changed since this version")).font(.system(size: 12)).foregroundStyle(Color(\.secondary))
                            Spacer()
                            Button(tr("Restore")) { Task { await model.restore(version: selected); await load() } }
                                .buttonStyle(MainButton()).disabled(lines.allSatisfy { $0.kind == .same })
                        }
                        .padding(.horizontal, 20).padding(.vertical, 10)
                        ScrollView { DiffView(lines: lines).padding(.horizontal, 10).padding(.bottom, 20) }
                    }
                }
            }
        }
        .task(id: model.notes) { await load() }
        .task(id: selected) { await compare() }
    }

    private func load() async {
        versions = await model.versions()
        if !versions.contains(where: { $0.id == selected }) { selected = versions.first?.id }
        await compare()
    }

    private func compare() async {
        guard let selected else { return }
        let found = await model.diff(version: selected)
        if !Task.isCancelled { lines = found }
    }

    private static func reason(_ reason: VersionReason) -> String {
        switch reason {
        case .edit: tr("edit")
        case .outsideChange: tr("change from outside the app")
        case .beforeMerge: tr("before a merge")
        case .beforeRestore: tr("before a restore")
        case .unsaved: tr("not saved because of a conflict")
        }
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
                        .buttonStyle(.plain)
                        if selected {
                            Button { model.close(item) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                                .buttonStyle(.plain).foregroundStyle(Color(\.secondary)).accessibilityLabel(tr("Close \(item.tool.name)"))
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
                                Button { selected = selected == change.path ? nil : change.path } label: {
                                    HStack {
                                        Image(systemName: selected == change.path ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold)).frame(width: 12)
                                        Text(AppModel.title(of: change.path)).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                                        Text(Self.detail(change)).font(.system(size: 12)).foregroundStyle(Color(\.secondary))
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Button(tr("Undo")) { Task { await model.undo(change: change.path) } }.buttonStyle(MainButton(quiet: true))
                                    .accessibilityLabel(tr("Undo changes in \(AppModel.title(of: change.path))"))
                            }
                            .padding(.horizontal, 10).frame(height: 44)
                            if selected == change.path { DiffView(lines: lines).padding(.bottom, 10) }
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

    enum Choice { case ours, theirs, both }
    @State private var choices: [Int: Choice] = [:]

    private var open: Int { chunks.indices.count { isConflict(chunks[$0]) && choices[$0] == nil } }

    private func isConflict(_ chunk: MergeChunk) -> Bool { if case .conflict = chunk { true } else { false } }

    static func text(_ chunks: [MergeChunk], _ choices: [Int: Choice]) -> String {
        chunks.enumerated().flatMap { index, chunk -> [String] in
            switch chunk {
            case .agreed(let text): [text]
            case .conflict(_, let ours, let theirs):
                switch choices[index] ?? .both {
                case .ours: [ours]
                case .theirs: [theirs]
                case .both: [ours, theirs]
                }
            }
        }.joined(separator: "\n")
    }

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
                Button(tr("Save")) { onFinish(Self.text(chunks, choices)) }.buttonStyle(MainButton()).disabled(open > 0)
                if open > 0 { Text(tr("Left to choose: \(open)")).font(.system(size: 13)).foregroundStyle(Color(\.secondary)) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func option(_ name: String, _ text: String, _ index: Int, _ choice: Choice) -> some View {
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
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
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

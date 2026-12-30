import NoterCore
import SwiftUI

extension AppModel.Place {
    var hasList: Bool {
        switch self {
        case .today, .calendar, .review, .graph, .trash, .board, .settings: false
        case .all, .folder, .tag: true
        }
    }

    /// A note opens next to it instead of taking its place.
    var showsNotesBeside: Bool {
        switch self {
        case .board, .graph, .calendar, .review: true
        default: false
        }
    }
}

extension AppModel {
    func createBoard(_ name: String) async {
        if let path = await newBoard(name) { place = .board(path) }
    }
}

// MARK: Sidebar

struct BoardsSection<Row: View>: View {
    let model: AppModel
    @ViewBuilder let row: (NoteSummary) -> Row
    @State private var name: String?
    @FocusState private var naming: Bool

    var body: some View {
        SidebarSection(part: .boards, add: (tr("New board"), { name = ""; naming = true })) { rows }
    }

    @ViewBuilder private var rows: some View {
        ForEach(model.boards, id: \.path) { board in
            row(board).contextMenu { BoardFileMenu(model: model, path: board.path) }
        }
        if name != nil {
            TextField(tr("Board name"), text: Binding(get: { name ?? "" }, set: { name = $0 }))
                .textFieldStyle(.plain).font(.system(size: 13)).focused($naming)
                .padding(.horizontal, 10).frame(height: 28)
                .onSubmit { let title = name ?? ""; name = nil; Task { await model.createBoard(title) } }
                .onExitCommand { name = nil }
        }
    }
}

struct BoardFileMenu: View {
    let model: AppModel
    let path: String

    var body: some View {
        Button(tr("Show in Finder")) {
            if let vault = model.vault { NSWorkspace.shared.activateFileViewerSelecting([vault.appending(path: path)]) }
        }
        Divider()
        Button(tr("Move to Trash")) { Task { await model.delete(path) } }
    }
}

// MARK: Board

struct BoardPane: View {
    let model: AppModel

    var body: some View {
        Group {
            if let board = model.board {
                if let conflict = board.conflict {
                    ScrollView {
                        ConflictEditor(
                            title: tr("This board was changed in two places"),
                            detail: conflict.detail,
                            oursName: conflict.names.ours, theirsName: conflict.names.theirs, chunks: conflict.chunks
                        ) { text in Task { await model.resolveConflict(in: board, with: text) } }
                        .frame(maxWidth: 580).padding(.horizontal, 44).padding(.top, 76).padding(.bottom, 40)
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    BoardView(model: model, state: BoardState(document: board, model: model)).id(ObjectIdentifier(board))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PaneBackground(color: \.content, from: .window))
    }
}

struct BoardView: View {
    static let columnWidth = 270.0
    private static let space = "board"

    let model: AppModel
    @State private var state: BoardState
    @State private var deleting: ColumnItem?
    @GestureState private var held = false
    @FocusState private var focus: BoardFocus?
    @Environment(\.undoManager) private var undoManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: AppModel, state: BoardState) {
        self.model = model
        _state = State(initialValue: state)
    }

    private var motion: Animation? { reduceMotion ? nil : .smooth(duration: 0.2) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BoardHeader(model: model, state: state)
            ScrollViewReader { scroller in
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(state.arranged) { column in
                            ColumnView(model: model, state: state, column: column, focus: $focus, space: Self.space) { deleting = column }
                                .place(.column(column.id), in: state, space: Self.space)
                                .opacity(state.drag?.columnID == column.id ? 0.25 : 1)
                                .id(column.id)
                        }
                        newColumn
                    }
                    .padding(.horizontal, 20).padding(.bottom, 16)
                    .animation(motion, value: state.arranged)
                }
                .task(id: state.edge) { await scroll(scroller) }
            }
        }
        .place(.board, in: state, space: Self.space)
        .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { state.origin = $0 }
        .coordinateSpace(.named(Self.space))
        .overlay(alignment: .topLeading) { if let drag = state.drag { LiftedView(state: state, drag: drag) } }
        .gesture(dragging)
        .onChange(of: held) { if !held { land() } }
        .onChange(of: state.document.text) { state.readText() }
        .task(id: NotesKey(links: state.links, changed: model.notes.map(\.modifiedMs))) { await state.readNotes() }
        .onChange(of: undoManager, initial: true) { state.undoManager = undoManager }
        .onChange(of: focus) { old, _ in if case .field(let field) = old, field == state.field { state.finish() } }
        .onDisappear {
            state.finish()
            undoManager?.removeAllActions(withTarget: state)
        }
        .confirmationDialog(tr("Delete this column and its cards?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { column in
            Button(tr("Delete"), role: .destructive) { state.deleteColumn(column) }
        } message: { Text(tr("“\($0.title)” has cards: \($0.cards.count).")) }
    }

    /// The notes on cards are read again when a link or a note changes.
    private struct NotesKey: Equatable {
        let links: [String]
        let changed: [Int64]
    }

    @ViewBuilder private var newColumn: some View {
        Group {
            if state.field == .newColumn {
                BoardTextField(state: state, field: .newColumn, prompt: tr("Column name"), focus: $focus)
                    .font(.system(size: 13.5, weight: .semibold))
                    .padding(.horizontal, 12).frame(height: 38).background(Color(\.text).opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
            } else {
                Button { state.write(.newColumn) } label: {
                    Label(tr("Add column"), systemImage: "plus").font(.system(size: 13)).foregroundStyle(Color(\.secondary))
                        .padding(.horizontal, 12).frame(height: 38).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(width: 200, alignment: .leading)
    }

    // MARK: Dragging

    private var dragging: some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(Self.space))
            .updating($held) { _, held, _ in held = true }
            .onChanged { value in
                if state.drag == nil { state.lift(at: value.startLocation) }
                state.drag(by: value.translation, pointer: value.location)
            }
    }

    /// Runs when the button is released and also when the system takes the drag away.
    private func land() {
        guard state.drag != nil else { return }
        state.drop()
        guard let motion else { return state.clear() }
        withAnimation(motion) { state.settle() } completion: { state.clear() }
    }

    private func scroll(_ scroller: ScrollViewProxy) async {
        while let edge = state.edge, let next = state.hiddenColumn(edge) {
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled else { return }
            withAnimation(motion) { scroller.scrollTo(next) }
            state.follow()
        }
    }
}

/// The picture of what is being dragged.
private struct LiftedView: View {
    let state: BoardState
    let drag: BoardDrag
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch drag.lifted {
            case .card(let item): CardView(item: item, details: state.details) {}
            case .column(let item): LiftedColumn(column: item, details: state.details).frame(height: drag.start.height, alignment: .top).clipped()
            }
        }
        .frame(width: drag.start.width)
        .scaleEffect(drag.landed || reduceMotion ? 1 : 1.02)
        .shadow(color: .black.opacity(drag.landed ? 0 : 0.18), radius: 14, y: 6)
        .offset(x: drag.start.minX + state.offset.width, y: drag.start.minY + state.offset.height)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

extension View {
    func place(_ spot: BoardSpot, in state: BoardState, space: String) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { state.frames[spot] = $0 }
    }
}

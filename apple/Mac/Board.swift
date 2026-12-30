import NoterCore
import SwiftUI

struct CardItem: Identifiable, Equatable {
    /// Made from the text, because the file has no ids. It stays the same when the card moves.
    let id: String
    let column: Int
    let index: Int
    let card: BoardCard
}

struct ColumnItem: Identifiable, Equatable {
    let id: String
    let index: Int
    let title: String
    var completes = false
    var cards: [CardItem]
}

enum BoardField: Hashable { case newColumn, title(String), newCard(String), card(String) }
enum BoardFocus: Hashable { case field(BoardField), card(String) }
/// What a frame on screen belongs to.
enum BoardSpot: Hashable { case board, card(String), column(String), header(String) }
/// The side of the board or of a column where something is held, so that the view scrolls there.
enum BoardEdge { case left, right, up, down }

/// Something lifted from the board and the place where it would land.
struct BoardDrag {
    enum Lifted: Equatable { case card(CardItem), column(ColumnItem) }
    let lifted: Lifted
    /// Where it was on screen.
    let start: CGRect
    var column: Int
    var index: Int
    /// The board has the new order already; only the picture is still on its way.
    var landed = false

    var cardID: String? { if case .card(let item) = lifted { item.id } else { nil } }
    var columnID: String? { if case .column(let item) = lifted { item.id } else { nil } }
}

/// An open board: what is on screen, what is being written and what is being dragged.
/// Its text lives in a `Document`, so saving, merging and conflicts work as for notes.
@Observable
final class BoardState {
    let document: Document
    private(set) var columns: [ColumnItem] = []
    private(set) var details = CardDetails()
    /// Cards without these words are dimmed.
    var query = ""
    private(set) var field: BoardField?
    var draft = ""
    private(set) var drag: BoardDrag?
    private(set) var edge: BoardEdge?
    /// How far the lifted thing is from its start. Apart from `drag`, so that only its picture follows each movement.
    private(set) var offset = CGSize.zero
    @ObservationIgnored private var pointer = CGPoint.zero
    @ObservationIgnored var frames: [BoardSpot: CGRect] = [:]
    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private var shown: String?

    init(document: Document, model: AppModel) {
        (self.document, self.model) = (document, model)
        readText()
    }

    // MARK: Text and edits

    /// Reads the board again when its text is not the one on screen.
    func readText() {
        let text = document.text
        guard shown != text else { return }
        shown = text
        var seen: [String: Int] = [:]
        func id(_ name: String) -> String {
            seen[name, default: 0] += 1
            return "\(name)#\(seen[name] ?? 0)"
        }
        let board = readBoard(text: text)
        details.fields = board.cardFields.map { Set($0.compactMap(CardField.init)) } ?? CardField.usual
        columns = board.columns.enumerated().map { at, column in
            ColumnItem(id: id("column " + column.title), index: at, title: column.title, completes: column.completes, cards: column.cards.enumerated().map {
                CardItem(id: id("card " + $1.text), column: at, index: $0, card: $1)
            })
        }
        // The card being written was changed elsewhere: the words stay on screen as a new card.
        if case .card(let id) = field, card(id) == nil { field = columns.first.map { .newCard($0.id) } }
    }

    /// Targets of all links on the board.
    var links: [String] { Set(columns.flatMap(\.cards).flatMap(\.card.links)).sorted() }

    /// Reads what cards show from the notes they link to.
    func readNotes() async {
        let (path, targets) = (document.path, links)
        guard let found = await model.attempt({ try $0.cardNotes(from: path, targets: targets) }) else { return }
        let notes = Dictionary(found.map { ($0.target, $0) }, uniquingKeysWith: { first, _ in first })
        if notes != details.notes { details.notes = notes }
    }

    func show(_ fields: Set<CardField>) { apply(.showFields(fields: fields == CardField.usual ? nil : fields.map(\.id).sorted())) }

    func matches(_ item: CardItem) -> Bool {
        query.split(separator: " ").allSatisfy { item.card.text.localizedStandardContains($0) }
    }

    func card(_ id: String) -> CardItem? { columns.lazy.flatMap(\.cards).first { $0.id == id } }
    func column(_ id: String) -> ColumnItem? { columns.first { $0.id == id } }

    func apply(_ edit: BoardEdit) {
        do {
            let (old, new) = (document.text, try editBoard(text: document.text, edit: edit))
            guard new != old else { return }
            document.write(new)
            readText()
            undoable(from: new, to: old)
            Task { await model.save(document) }
        } catch {
            model.report(error)
        }
    }

    private func undoable(from new: String, to old: String) {
        undoManager?.registerUndo(withTarget: self) { state in MainActor.assumeIsolated { state.goBack(from: new, to: old) } }
    }

    private func goBack(from new: String, to old: String) {
        undoable(from: old, to: new)
        Task {
            await model.save(document)
            guard document.conflict == nil else { return }
            // Compared with the text the edit made, so a change from outside in the meantime stays.
            document.base = new
            document.write(old)
            readText()
            await model.save(document)
        }
    }

    // MARK: Writing in place

    func write(_ field: BoardField) {
        finish()
        self.field = field
        draft = switch field {
        case .card(let id): card(id)?.card.text ?? ""
        case .title(let id): column(id)?.title ?? ""
        case .newCard, .newColumn: ""
        }
    }

    func cancel() { (field, draft) = (nil, "") }

    /// Keeps what was written. Empty text changes nothing.
    func finish() {
        let (written, text) = (field, draft.trimmingCharacters(in: .whitespacesAndNewlines))
        cancel()
        guard !text.isEmpty else { return }
        switch written {
        case .newColumn: apply(.addColumn(title: text))
        case .title(let id): if let item = column(id) { apply(.renameColumn(column: UInt32(item.index), title: text)) }
        case .newCard(let id): if let item = column(id) { apply(.addCard(column: UInt32(item.index), text: text)) }
        case .card(let id): if let item = card(id) { apply(.editCard(column: UInt32(item.column), card: UInt32(item.index), text: text)) }
        case nil: break
        }
    }

    /// Keeps the text after Return and tells what gets the focus: a new card is followed by the next one.
    func submit() -> BoardFocus? {
        let (written, more) = (field, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        let edited = if case .card(let id) = written { card(id) } else { CardItem?.none }
        finish()
        if case .newCard = written, more {
            field = written
            return field.map(BoardFocus.field)
        }
        return edited.map { .card(columns[$0.column].cards[$0.index].id) }
    }

    // MARK: Cards

    enum Direction { case up, down, left, right }

    func complete(_ item: CardItem) { apply(.completeCard(column: UInt32(item.column), card: UInt32(item.index), done: !item.card.done)) }
    func delete(_ item: CardItem) { apply(.deleteCard(column: UInt32(item.column), card: UInt32(item.index))) }

    private func place(_ item: CardItem, _ direction: Direction) -> (column: Int, index: Int)? {
        switch direction {
        case .up: item.index > 0 ? (item.column, item.index - 1) : nil
        case .down: item.index + 1 < columns[item.column].cards.count ? (item.column, item.index + 1) : nil
        case .left: item.column > 0 ? (item.column - 1, min(item.index, columns[item.column - 1].cards.count)) : nil
        case .right: item.column + 1 < columns.count ? (item.column + 1, min(item.index, columns[item.column + 1].cards.count)) : nil
        }
    }

    func canMove(_ item: CardItem, _ direction: Direction) -> Bool { place(item, direction) != nil }

    func move(_ item: CardItem, _ direction: Direction) {
        if let to = place(item, direction) { move(item, to: to) }
    }

    private func move(_ item: CardItem, to place: (column: Int, index: Int)) {
        apply(.moveCard(column: UInt32(item.column), card: UInt32(item.index), toColumn: UInt32(place.column), to: UInt32(place.index)))
    }

    /// The card next to this one, for moving the focus.
    func neighbour(of item: CardItem, _ direction: Direction) -> CardItem? {
        switch direction {
        case .up, .down: place(item, direction).map { columns[$0.column].cards[$0.index] }
        case .left: columns[..<item.column].last { !$0.cards.isEmpty }.map { $0.cards[min(item.index, $0.cards.count - 1)] }
        case .right: columns[(item.column + 1)...].first { !$0.cards.isEmpty }.map { $0.cards[min(item.index, $0.cards.count - 1)] }
        }
    }

    func link(_ item: CardItem, to path: String) async {
        guard let target = await model.attempt({ try $0.linkTarget(path: path) }), let item = card(item.id) else { return }
        apply(.linkCard(column: UInt32(item.column), card: UInt32(item.index), target: target))
    }

    func createNote(from item: CardItem) async {
        let (folder, title, standard) = (document.folder, item.card.title.isEmpty ? tr("Untitled") : item.card.title, AppModel.addsStandardProperties)
        guard let path = await model.attempt({ try $0.createNote(folder: folder, title: title, start: .ofFolder, standard: standard) }) else { return }
        await link(item, to: path)
        await model.reload()
        await model.show(path)
    }

    // MARK: Columns

    func moveColumn(_ item: ColumnItem, to index: Int) { apply(.moveColumn(column: UInt32(item.index), to: UInt32(index))) }
    func deleteColumn(_ item: ColumnItem) { apply(.deleteColumn(column: UInt32(item.index))) }

    // MARK: Dragging

    /// Columns with the lifted card or column already in its new place, so the others make room for it.
    var arranged: [ColumnItem] {
        guard let drag, !drag.landed else { return columns }
        var result = columns
        switch drag.lifted {
        case .card(let item):
            result[item.column].cards.remove(at: item.index)
            result[drag.column].cards.insert(item, at: drag.index)
        case .column(let item):
            result.remove(at: item.index)
            result.insert(item, at: drag.index)
        }
        return result
    }

    func lift(at point: CGPoint) {
        guard drag == nil, let column = columns.first(where: { frames[.column($0.id)]?.contains(point) == true }) else { return }
        offset = .zero
        if let card = column.cards.first(where: { frames[.card($0.id)]?.contains(point) == true }), let frame = frames[.card(card.id)] {
            guard field != .card(card.id) else { return }
            drag = BoardDrag(lifted: .card(card), start: frame, column: card.column, index: card.index)
        } else if frames[.header(column.id)]?.contains(point) == true, field != .title(column.id), let frame = frames[.column(column.id)] {
            drag = BoardDrag(lifted: .column(column), start: frame, column: column.index, index: column.index)
        }
    }

    func drag(by offset: CGSize, pointer: CGPoint) {
        (self.offset, self.pointer) = (offset, pointer)
        follow()
    }

    /// Finds the place under the lifted thing; also after the view has scrolled below it.
    /// Places are compared with its middle, which is what the eye follows.
    func follow() {
        guard let drag, !drag.landed else { return }
        var next = drag
        let middle = CGPoint(x: drag.start.midX + offset.width, y: drag.start.midY + offset.height)
        switch drag.lifted {
        case .card(let item):
            let distance = { (column: ColumnItem) in self.frames[.column(column.id)].map { max($0.minX - self.pointer.x, self.pointer.x - $0.maxX, 0) } ?? .infinity }
            if let target = columns.min(by: { distance($0) < distance($1) }) {
                next.column = target.index
                next.index = target.cards.count { $0.id != item.id && (frames[.card($0.id)]?.midY ?? .infinity) < middle.y }
            }
        case .column(let item):
            next.index = columns.count { $0.id != item.id && (frames[.column($0.id)]?.midX ?? .infinity) < middle.x }
        }
        if (next.column, next.index) != (drag.column, drag.index) { self.drag = next }
        let edge = edge(for: next)
        if edge != self.edge { self.edge = edge }
    }

    private func edge(for drag: BoardDrag) -> BoardEdge? {
        guard let board = frames[.board] else { return nil }
        if pointer.x < board.minX + 40 { return .left }
        if pointer.x > board.maxX - 40 { return .right }
        guard drag.cardID != nil, let column = frames[.column(columns[drag.column].id)] else { return nil }
        return pointer.y < column.minY + 60 ? .up : pointer.y > column.maxY - 60 ? .down : nil
    }

    /// The nearest column that is not fully on screen.
    func hiddenColumn(_ edge: BoardEdge) -> String? {
        guard let board = frames[.board] else { return nil }
        let frame = { (column: ColumnItem) in self.frames[.column(column.id)] ?? .null }
        return edge == .left ? columns.last { frame($0).minX < board.minX }?.id : edge == .right ? columns.first { frame($0).maxX > board.maxX }?.id : nil
    }

    /// Writes the new order at once; `clear` follows when the picture has reached its place.
    func drop() {
        guard let drag, !drag.landed else { return }
        self.drag?.landed = true
        edge = nil
        switch drag.lifted {
        case .card(let item): if (item.column, item.index) != (drag.column, drag.index) { move(item, to: (drag.column, drag.index)) }
        case .column(let item): if item.index != drag.index { moveColumn(item, to: drag.index) }
        }
    }

    func settle() {
        guard let drag, let home = frames[drag.cardID.map(BoardSpot.card) ?? .column(drag.columnID ?? "")] else { return }
        offset = CGSize(width: home.minX - drag.start.minX, height: home.minY - drag.start.minY)
    }

    func clear() { drag = nil }
}

extension AppModel.Place {
    var hasList: Bool {
        switch self {
        case .today, .calendar, .graph, .trash, .board, .settings: false
        case .all, .folder, .tag: true
        }
    }

    /// A note opens next to it instead of taking its place.
    var showsNotesBeside: Bool {
        switch self {
        case .board, .graph, .calendar: true
        default: false
        }
    }
}

extension AppModel {
    var boards: [NoteSummary] {
        notes.filter { $0.board && !$0.path.hasPrefix("templates/") }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func createBoard(_ name: String) async {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let columns = [tr("To do"), tr("In progress"), tr("Done")]
        guard let path = await attempt({ try $0.createBoard(folder: "", title: name, columns: columns) }) else { return }
        await reload()
        place = .board(path)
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
                            detail: tr("Choose what stays. Your version is also saved in the history."),
                            oursName: tr("Yours"), theirsName: tr("From disk"), chunks: conflict.chunks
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

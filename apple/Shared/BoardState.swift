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

extension NotesModel {
    var boards: [NoteSummary] {
        notes.filter { $0.board && !$0.path.hasPrefix("templates/") }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// Makes a board with the usual columns. Returns its path.
    func newBoard(_ name: String) async -> String? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        let columns = [tr("To do"), tr("In progress"), tr("Done")]
        let path = await attempt(.writing([""])) { try $0.createBoard(folder: "", title: name, columns: columns) }
        await reload()
        return path
    }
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
    var draft = "" { didSet { writeDate(after: oldValue) } }
    /// The text of a card before it was edited.
    @ObservationIgnored private var original = ""
    private(set) var drag: BoardDrag?
    private(set) var edge: BoardEdge?
    /// How far the lifted thing is from its start. Apart from `drag`, so that only its picture follows each movement.
    private(set) var offset = CGSize.zero
    @ObservationIgnored private var pointer = CGPoint.zero
    @ObservationIgnored var frames: [BoardSpot: CGRect] = [:]
    /// The corner of the board on the window.
    @ObservationIgnored var origin = CGPoint.zero
    func windowFrame(of item: CardItem) -> CGRect? { frames[.card(item.id)]?.offsetBy(dx: origin.x, dy: origin.y) }
    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored private let model: NotesModel
    @ObservationIgnored private var shown: String?

    init(document: Document, model: NotesModel) {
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
        original = draft
    }

    private var writesDates: Bool {
        let isOn = UserDefaults.standard.object(forKey: Preference.dateWords) as? Bool ?? true
        return switch field { case .card, .newCard: isOn; default: false }
    }

    /// Turns `@tomorrow` at the end of the text into the date once the word has ended. Words elsewhere wait for `finish`,
    /// because changing the text would move the caret.
    private func writeDate(after old: String) {
        guard writesDates, draft.utf16.count == old.utf16.count + 1, draft.hasPrefix(old), let last = draft.last, last == "\n" || MarkdownEdit.endsWord(String(last)),
              let date = MarkdownEdit.date(inCard: draft, endingAt: old.utf16.count) else { return }
        draft = (draft as NSString).replacingCharacters(in: date.range, with: date.text)
    }

    /// The text with all new words such as `@tomorrow` as dates.
    private func dated(_ text: String) -> String {
        guard writesDates else { return text }
        var (text, at) = (text as NSString, 0)
        while at <= text.length {
            let rest = NSRange(location: at, length: text.length - at)
            let end = text.rangeOfCharacter(from: CharacterSet(charactersIn: " \t\n,.;:!?)"), range: rest).location
            at = (end == NSNotFound ? text.length : end) + 1
            guard let date = MarkdownEdit.date(inCard: text as String, endingAt: at - 1), !original.contains(text.substring(with: date.range)) else { continue }
            text = text.replacingCharacters(in: date.range, with: date.text) as NSString
            at += date.text.utf16.count - date.range.length
        }
        return text as String
    }

    func cancel() { (field, draft) = (nil, "") }

    /// Keeps what was written. Empty text changes nothing.
    func finish() {
        let (written, text) = (field, dated(draft.trimmingCharacters(in: .whitespacesAndNewlines)))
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

    /// To the end of another column.
    func move(_ item: CardItem, toColumn column: Int) { move(item, to: (column, columns[column].cards.count)) }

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

    /// Returns the path of the note.
    func createNote(from item: CardItem) async -> String? {
        let (folder, title, standard) = (document.folder, item.card.title.isEmpty ? tr("Untitled") : item.card.title, NotesModel.addsStandardProperties)
        guard let path = await model.attempt(.writing([folder]), { try $0.createNote(folder: folder, title: title, start: .ofFolder, standard: standard) }) else { return nil }
        await link(item, to: path)
        await model.reload()
        return path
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

    /// For a card that the system carries: it knows which one was lifted, not from where.
    func lift(card id: String) {
        guard drag == nil, let item = card(id), let frame = frames[.card(id)] else { return }
        offset = .zero
        drag = BoardDrag(lifted: .card(item), start: frame, column: item.column, index: item.index)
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

    func clear() { (drag, edge) = (nil, nil) }
}

extension View {
    /// Remembers where this is, to find the place for something that is dragged.
    func place(_ spot: BoardSpot, in state: BoardState, space: String) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { state.frames[spot] = $0 }
    }
}

import NoterCore
import SwiftUI

struct BoardHeader: View {
    let model: AppModel
    let state: BoardState
    @State private var title = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            TextField(tr("Title"), text: $title)
                .textFieldStyle(.plain).font(.system(size: 22, weight: .bold)).tracking(-0.4).focused($focused)
                .onSubmit { focused = false }
                .onChange(of: focused) { if !focused { rename() } }
            HStack(spacing: 0) {
                IconButton(symbol: "plus.rectangle.portrait", label: tr("Add column")) { state.write(.newColumn) }
                Menu { BoardFileMenu(model: model, path: state.document.path) } label: {
                    Image(systemName: "ellipsis").font(.system(size: 14.5)).frame(width: 34, height: 34)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).accessibilityLabel(tr("More"))
            }
            .padding(3).floating()
        }
        .padding(.leading, 24).padding(.trailing, 16).padding(.top, 12).padding(.bottom, 14)
        .onChange(of: state.document.path, initial: true) { title = state.document.title }
    }

    private func rename() {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != state.document.title else { title = state.document.title; return }
        Task {
            await model.move(state.document.path, to: state.document.folder, title: name)
            title = state.document.title
        }
    }
}

/// Writing in place. Return keeps the text, Escape leaves it, Option-Return starts a new line.
struct BoardTextField: View {
    @Bindable var state: BoardState
    let field: BoardField
    let prompt: String
    let focus: FocusState<BoardFocus?>.Binding

    var body: some View {
        TextField(prompt, text: $state.draft, axis: .vertical)
            .textFieldStyle(.plain)
            .focused(focus, equals: .field(field))
            .onSubmit { moveFocus(to: state.submit()) }
            .onExitCommand {
                state.cancel()
                if case .card(let id) = field { moveFocus(to: .card(id)) }
            }
            .onAppear { moveFocus(to: .field(field)) }
    }

    /// Later, because a view that has just been replaced passes its focus on to a neighbour.
    private func moveFocus(to place: BoardFocus?) { Task { focus.wrappedValue = place } }
}

struct ColumnView: View {
    let model: AppModel
    let state: BoardState
    let column: ColumnItem
    let focus: FocusState<BoardFocus?>.Binding
    let space: String
    let onDelete: () -> Void
    @State private var linking: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var newCard: BoardField { .newCard(column.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.place(.header(column.id), in: state, space: space)
            ScrollViewReader { scroller in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(column.cards) { item in
                            card(item).place(.card(item.id), in: state, space: space).id(item.id)
                        }
                        if state.field == newCard {
                            BoardTextField(state: state, field: newCard, prompt: tr("New card"), focus: focus)
                                .font(.system(size: 13.5)).lineSpacing(3).cardSurface(outline: \.accent).id(newCard)
                        }
                    }
                    .padding(.horizontal, 8).padding(.bottom, 4)
                }
                .scrollIndicators(.never)
                .onChange(of: state.field == newCard ? column.cards.count : nil) { if state.field == newCard { scroller.scrollTo(newCard, anchor: .bottom) } }
                .task(id: state.edge) { await scroll(scroller) }
            }
            Button { state.write(newCard) } label: {
                Label(tr("Add card"), systemImage: "plus").font(.system(size: 13)).foregroundStyle(Color(\.secondary))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).frame(height: 38).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(width: BoardView.columnWidth)
        .background(Color(\.text).opacity(0.04), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain).accessibilityLabel(column.title)
    }

    private var header: some View {
        HStack(spacing: 8) {
            if state.field == .title(column.id) {
                BoardTextField(state: state, field: .title(column.id), prompt: tr("Column name"), focus: focus).font(.system(size: 13.5, weight: .semibold))
            } else {
                ColumnTitle(column: column).onTapGesture(count: 2) { state.write(.title(column.id)) }
            }
            Spacer(minLength: 0)
            Menu {
                Button(tr("Add card")) { state.write(newCard) }
                Button(tr("Rename")) { state.write(.title(column.id)) }
                Divider()
                Button(tr("Move left")) { state.moveColumn(column, to: column.index - 1) }.disabled(column.index == 0)
                Button(tr("Move right")) { state.moveColumn(column, to: column.index + 1) }.disabled(column.index + 1 == state.columns.count)
                Divider()
                Button(tr("Delete column")) { column.cards.isEmpty ? state.deleteColumn(column) : onDelete() }
            } label: { Image(systemName: "ellipsis").font(.system(size: 13)).foregroundStyle(Color(\.secondary)).frame(width: 28, height: 28).contentShape(Rectangle()) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).accessibilityLabel(tr("Column actions"))
        }
        .padding(.leading, 14).padding(.trailing, 8).frame(minHeight: 44).contentShape(Rectangle())
    }

    @ViewBuilder private func card(_ item: CardItem) -> some View {
        if state.field == .card(item.id) {
            BoardTextField(state: state, field: .card(item.id), prompt: "", focus: focus)
                .font(.system(size: 13.5)).lineSpacing(3).cardSurface(outline: \.accent)
        } else {
            CardView(item: item, focused: focus.wrappedValue == .card(item.id)) { state.complete(item) }
                .opacity(state.drag?.cardID == item.id ? 0 : 1)
                .background(Color(\.text).opacity(state.drag?.cardID == item.id ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 12))
                .environment(\.openURL, OpenURLAction { url in
                    Task { await model.open(CardText.target(of: url), from: state.document.path) }
                    return .handled
                })
                .onTapGesture(count: 2) { state.write(.card(item.id)) }
                .simultaneousGesture(TapGesture().onEnded { if state.field == nil { focus.wrappedValue = .card(item.id) } })
                .focusable().focusEffectDisabled()
                .focused(focus, equals: .card(item.id))
                .onKeyPress(phases: .down) { press(item, $0) }
                .contextMenu { menu(item) }
                .popover(isPresented: Binding(get: { linking == item.id }, set: { if !$0 { linking = nil } }), arrowEdge: .trailing) {
                    NotePicker(notes: model.allNotes) { note in
                        linking = nil
                        Task { await state.link(item, to: note.path) }
                    }
                }
                .transition(.opacity)
        }
    }

    @ViewBuilder private func menu(_ item: CardItem) -> some View {
        Button(item.card.done ? tr("Mark as not done") : tr("Mark as done")) { state.complete(item) }
        Button(tr("Edit")) { state.write(.card(item.id)) }
        Divider()
        ForEach(item.card.links, id: \.self) { name in
            Button(tr("Open \(name)")) { Task { await model.open(LinkTarget(name: name, wiki: true), from: state.document.path) } }
        }
        Button(tr("Create a note from the card")) { Task { await state.createNote(from: item) } }
        Button(tr("Link a note…")) { linking = item.id }
        Divider()
        ForEach(Self.moves, id: \.name) { move in
            Button(move.name) { state.move(item, move.direction) }.disabled(!state.canMove(item, move.direction))
        }
        Divider()
        Button(tr("Delete")) { state.delete(item) }
    }

    private static var moves: [(name: String, direction: BoardState.Direction)] {
        [(tr("Move left"), .left), (tr("Move right"), .right), (tr("Move up"), .up), (tr("Move down"), .down)]
    }

    private func press(_ item: CardItem, _ press: KeyPress) -> KeyPress.Result {
        let direction: BoardState.Direction? = switch press.key {
        case .upArrow: .up
        case .downArrow: .down
        case .leftArrow: .left
        case .rightArrow: .right
        default: nil
        }
        if let direction {
            if press.modifiers.contains(.command) {
                state.move(item, direction)
                // In another column it is a new view, which does not have the focus yet.
                Task { focus.wrappedValue = .card(item.id) }
            } else if let next = state.neighbour(of: item, direction) {
                focus.wrappedValue = .card(next.id)
            }
            return .handled
        }
        switch press.key {
        case .return: state.write(.card(item.id))
        case .space: state.complete(item)
        case .delete, .deleteForward: state.delete(item)
        default: return .ignored
        }
        return .handled
    }

    private func scroll(_ scroller: ScrollViewProxy) async {
        while let edge = state.edge, edge == .up || edge == .down, let drag = state.drag, drag.column == column.index {
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, !column.cards.isEmpty else { return }
            let index = min(max(drag.index + (edge == .up ? -2 : 2), 0), column.cards.count - 1)
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { scroller.scrollTo(column.cards[index].id, anchor: edge == .up ? .top : .bottom) }
            state.follow()
        }
    }
}

private struct ColumnTitle: View {
    let column: ColumnItem

    var body: some View {
        HStack(spacing: 8) {
            Text(column.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
            Text("\(column.cards.count)").font(.system(size: 12.5)).foregroundStyle(Color(\.secondary)).monospacedDigit()
        }
        .contentShape(Rectangle())
    }
}

/// A column while it is dragged: only what fits on screen, without anything to press.
struct LiftedColumn: View {
    let column: ColumnItem

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ColumnTitle(column: column).padding(.horizontal, 6).frame(height: 36)
            ForEach(column.cards.prefix(12)) { item in CardView(item: item) {} }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(Color(\.sidebar), in: RoundedRectangle(cornerRadius: 16))
    }
}

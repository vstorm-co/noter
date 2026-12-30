import NoterCore
import SwiftUI

struct BoardHeader: View {
    @Environment(\.windowButtons) private var windowButtons
    let model: AppModel
    let state: BoardState
    @State private var title = ""
    @State private var searching = false
    @State private var choosing = false
    @FocusState private var typing: Bool
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            TextField(tr("Title"), text: $title)
                .textFieldStyle(.plain).font(.system(size: 22, weight: .bold)).tracking(-0.4).focused($focused)
                .onSubmit { focused = false }
                .onChange(of: focused) { if !focused { rename() } }
            HStack(spacing: 0) {
                if searching {
                    TextField(tr("Find on the board"), text: Binding(get: { state.query }, set: { state.query = $0 }))
                        .textFieldStyle(.plain).font(.system(size: 13.5)).focused($typing).frame(width: 170).padding(.leading, 13)
                        .onExitCommand { endSearch() }
                        .onAppear { typing = true }
                    IconButton(symbol: "xmark", label: tr("End the search")) { endSearch() }
                } else {
                    IconButton(symbol: "magnifyingglass", label: tr("Find on the board")) { searching = true }
                }
                IconButton(symbol: "slider.horizontal.3", label: tr("What cards show"), active: choosing) { choosing.toggle() }
                    .popover(isPresented: $choosing, arrowEdge: .bottom) { CardFieldsMenu(model: model, state: state) }
                IconButton(symbol: "plus.rectangle.portrait", label: tr("Add column")) { state.write(.newColumn) }
                Menu { BoardFileMenu(model: model, path: state.document.path) } label: {
                    Image(systemName: "ellipsis").font(.system(size: 14.5)).frame(width: 34, height: 34)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).accessibilityLabel(tr("More"))
            }
            .padding(3).floating()
        }
        .padding(.leading, max(24, windowButtons + 8)).padding(.trailing, 16).padding(.top, 12).padding(.bottom, 14)
        .onChange(of: state.document.path, initial: true) { title = state.document.title }
    }

    private func endSearch() {
        state.query = ""
        searching = false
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
    @State private var hovered = false
    @AppStorage(Preference.columnWidth) private var width = BoardView.columnWidth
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
        .frame(width: width)
        .background(Color(\.text).opacity(0.04), in: RoundedRectangle(cornerRadius: 16))
        .onHover { hovered = $0 }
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
            Button { state.write(newCard) } label: { Image(systemName: "plus").font(.system(size: 12, weight: .medium)).frame(width: 28, height: 28).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(Color(\.secondary)).opacity(hovered ? 1 : 0).help(tr("Add card")).accessibilityLabel(tr("Add card"))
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
            CardView(item: item, details: state.details, focused: focus.wrappedValue == .card(item.id)) { state.complete(item) }
                .opacity(state.drag?.cardID == item.id ? 0 : state.matches(item) ? 1 : 0.2)
                .background(Color(\.text).opacity(state.drag?.cardID == item.id ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 12))
                .environment(\.openURL, OpenURLAction { url in
                    open(CardText.target(of: url), of: item)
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

    private func open(_ target: LinkTarget, of item: CardItem) {
        if !model.noteBeside, target.wiki { model.growsFrom = state.windowFrame(of: item) }
        Task {
            await model.open(target, from: state.document.path)
            // It may have been a file for another app.
            if !model.noteBeside { model.growsFrom = nil }
        }
    }

    @ViewBuilder private func menu(_ item: CardItem) -> some View {
        Button(item.card.done ? tr("Mark as not done") : tr("Mark as done")) { state.complete(item) }
        Button(tr("Edit")) { state.write(.card(item.id)) }
        Divider()
        ForEach(item.card.links, id: \.self) { name in
            Button(tr("Open \(name)")) { open(LinkTarget(name: name, wiki: true), of: item) }
        }
        Button(tr("Create a note from the card")) { Task { if let path = await state.createNote(from: item) { await model.show(path) } } }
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
            if column.completes { Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(Color(\.secondary)).help(tr("Cards here are done")) }
            Text(column.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
            Text("\(column.cards.count)").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color(\.secondary)).monospacedDigit()
                .contentTransition(.numericText()).padding(.horizontal, 7).frame(height: 18).background(Color(\.text).opacity(0.06), in: Capsule())
        }
        .contentShape(Rectangle())
    }
}

/// A column while it is dragged: only what fits on screen, without anything to press.
struct LiftedColumn: View {
    let column: ColumnItem
    let details: CardDetails

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ColumnTitle(column: column).padding(.horizontal, 6).frame(height: 36)
            ForEach(column.cards.prefix(12)) { item in CardView(item: item, details: details) {} }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(Color(\.sidebar), in: RoundedRectangle(cornerRadius: 16))
    }
}

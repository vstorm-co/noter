import NoterCore
import SwiftUI

struct BoardsScreen: View {
    let model: PhoneModel
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        List {
            ForEach(model.boards, id: \.path) { board in
                Button { model.push(board.path) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "rectangle.split.3x1").foregroundStyle(Color(\.secondary)).frame(width: 24)
                        Text(board.title).lineLimit(1)
                        Spacer(minLength: 0)
                        if model.conflicted.contains(board.path) {
                            Image(systemName: "exclamationmark.triangle").foregroundStyle(Color(\.accent)).accessibilityLabel(tr("Changed on two devices"))
                        }
                        Text(board.changed).font(.subheadline).foregroundStyle(Color(\.secondary))
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).listRow()
                .swipeActions { Button(tr("Move to Trash"), systemImage: "trash") { Task { await model.delete(board.path) } }.tint(Color(\.secondary)) }
            }
            if model.boards.isEmpty {
                EmptyPlace(symbol: "rectangle.split.3x1", title: tr("No boards yet"), detail: tr("A board is a Markdown file with columns of tasks."), action: (tr("New board"), { name = ""; naming = true }))
                    .listRow().listRowSeparator(.hidden)
            }
        }
        .pageList().refreshable { await model.refresh() }.navigationTitle(tr("Boards"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button(tr("New board"), systemImage: "plus") { name = ""; naming = true } }
            SettingsButton(model: model)
        }
        .alert(tr("New board"), isPresented: $naming) {
            TextField(tr("Board name"), text: $name)
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Create")) { Task { await model.createBoard(name) } }
        }
    }
}

struct BoardScreen: View {
    let model: PhoneModel
    let place: FilePlace

    var body: some View {
        Group {
            if let board = model.board, board.path == place.path {
                if let conflict = board.conflict {
                    ConflictScreen(title: tr("This board was changed in two places"), conflict: conflict) { text in Task { await model.resolveConflict(in: board, with: text) } }
                } else {
                    BoardPages(model: model, document: board).id(ObjectIdentifier(board))
                }
            } else {
                Unopened(model: model, path: place.path, blocking: model.board)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(\.content))
        .navigationTitle(PhoneModel.title(of: place.path)).navigationBarTitleDisplayMode(.inline)
        .task(id: "\(place.path)|\(model.waiting.contains(place.path))") { await model.openBoard(place.path) }
    }
}

/// Columns side by side; one fills the screen and the next one looks in from the right.
private struct BoardPages: View {
    let model: PhoneModel
    let document: Document
    @State private var state: BoardState
    @State private var undo = UndoManager()
    @State private var canUndo = false
    @State private var linking: CardItem?
    @State private var writing: Writing?
    @State private var deleting: ColumnItem?
    @State private var column: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A text of the board being written in a sheet.
    struct Writing: Identifiable {
        let field: BoardField
        let title: String
        var id: BoardField { field }
    }

    init(model: PhoneModel, document: Document) {
        (self.model, self.document) = (model, document)
        _state = State(initialValue: BoardState(document: document, model: model))
    }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(state.columns) { item in
                    page(item).containerRelativeFrame(.horizontal) { width, _ in min(width - 68, 420) }.id(item.id)
                }
                Button { write(.newColumn, tr("New column")) } label: {
                    Label(tr("Add column"), systemImage: "plus").foregroundStyle(Color(\.secondary)).frame(maxWidth: .infinity, minHeight: 56)
                        .background(Color(\.text).opacity(0.04), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(.plain).containerRelativeFrame(.horizontal) { width, _ in min(width - 68, 420) }.id("new")
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden).scrollPosition(id: $column).contentMargins(.horizontal, 20, for: .scrollContent)
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: state.columns)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(tr("Undo"), systemImage: "arrow.uturn.backward") { undo.undo(); canUndo = undo.canUndo }.disabled(!canUndo)
            }
        }
        .onAppear { state.undoManager = undo }
        .onChange(of: document.text) { state.readText(); canUndo = undo.canUndo }
        .task(id: "\(state.links)|\(model.notes.hashValue)") { await state.readNotes() }
        .onDisappear { Task { await model.saveNow() } }
        .sheet(item: $writing) { CardSheet(state: state, writing: $0) }
        .sheet(isPresented: Binding(get: { linking != nil }, set: { if !$0 { linking = nil } })) {
            if let item = linking { NotePicker(model: model) { note in Task { await state.link(item, to: note.path) } } }
        }
        .confirmationDialog(tr("Delete this column and its cards?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { item in
            Button(tr("Delete"), role: .destructive) { state.deleteColumn(item) }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { Text($0.title) }
    }

    private func write(_ field: BoardField, _ title: String) {
        state.write(field)
        writing = Writing(field: field, title: title)
    }

    private func page(_ item: ColumnItem) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    if item.completes { Image(systemName: "checkmark").font(.footnote.weight(.semibold)).foregroundStyle(Color(\.secondary)).accessibilityLabel(tr("Cards here are done")) }
                    Text(item.title).font(.headline).lineLimit(2).accessibilityAddTraits(.isHeader)
                    Text("\(item.cards.count)").font(.subheadline).foregroundStyle(Color(\.secondary)).monospacedDigit()
                    Spacer(minLength: 0)
                    Menu {
                        Button(tr("Rename"), systemImage: "pencil") { write(.title(item.id), tr("Rename")) }
                        Button(tr("Move left"), systemImage: "arrow.left") { state.moveColumn(item, to: item.index - 1) }.disabled(item.index == 0)
                        Button(tr("Move right"), systemImage: "arrow.right") { state.moveColumn(item, to: item.index + 1) }.disabled(item.index == state.columns.count - 1)
                        Button(tr("Delete"), systemImage: "trash", role: .destructive) { if item.cards.isEmpty { state.deleteColumn(item) } else { deleting = item } }
                    } label: { Image(systemName: "ellipsis").foregroundStyle(Color(\.secondary)).frame(width: 44, height: 44).contentShape(Rectangle()) }
                        .accessibilityLabel(tr("Column actions"))
                }
                .padding(.leading, 4)
                ForEach(item.cards) { card($0) }
                Button { write(.newCard(item.id), item.title) } label: {
                    Label(tr("Add card"), systemImage: "plus").foregroundStyle(Color(\.secondary)).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain).padding(.leading, 6)
            }
            .padding(12)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(\.panel), in: RoundedRectangle(cornerRadius: 18, style: .continuous)).clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.vertical, 8)
    }

    private func card(_ item: CardItem) -> some View {
        BoardCardView(item: item, details: state.details) { state.complete(item) }
            .environment(\.openURL, OpenURLAction { url in
                Task { await model.open(CardText.target(of: url), from: document.path) }
                return .handled
            })
            .onTapGesture { write(.card(item.id), tr("Edit card")) }
            .accessibilityAction(named: tr("Edit")) { write(.card(item.id), tr("Edit card")) }
            .contextMenu {
                Button(item.card.done ? tr("Mark as not done") : tr("Mark as done"), systemImage: "checkmark.circle") { state.complete(item) }
                Button(tr("Edit"), systemImage: "pencil") { write(.card(item.id), tr("Edit card")) }
                Menu(tr("Move to"), systemImage: "arrow.left.arrow.right") {
                    ForEach(state.columns) { target in
                        Button(target.title) { state.move(item, toColumn: target.index) }.disabled(target.index == item.column)
                    }
                }
                Button(tr("Move up"), systemImage: "arrow.up") { state.move(item, .up) }.disabled(!state.canMove(item, .up))
                Button(tr("Move down"), systemImage: "arrow.down") { state.move(item, .down) }.disabled(!state.canMove(item, .down))
                Section {
                    ForEach(item.card.links, id: \.self) { name in
                        Button(tr("Open \(name)"), systemImage: "doc.text") { Task { await model.open(LinkTarget(name: name, wiki: true), from: document.path) } }
                    }
                    Button(tr("Link a note…"), systemImage: "link") { linking = item }
                    Button(tr("Create a note from the card"), systemImage: "square.and.pencil") { Task { if let path = await state.createNote(from: item) { model.push(path) } } }
                }
                Button(tr("Delete"), systemImage: "trash", role: .destructive) { state.delete(item) }
            }
    }
}

struct BoardCardView: View {
    let item: CardItem
    let details: CardDetails
    let complete: () -> Void

    private var card: BoardCard { item.card }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if details.shows(.checkbox) {
                Button(action: complete) { Tick(done: card.done) }.buttonStyle(.plain).padding(.leading, -8).padding(.vertical, -11)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 6 }
                    .accessibilityLabel(card.title).accessibilityValue(card.done ? tr("Completed") : tr("Open task")).accessibilityAddTraits(.isToggle)
            }
            VStack(alignment: .leading, spacing: 7) {
                CardText.text(card.name).strikethrough(card.done).foregroundStyle(Color(card.done ? \.secondary : \.text))
                if details.shows(.description), !card.description.isEmpty {
                    CardText.text(card.description, isDescription: true).font(.subheadline).foregroundStyle(Color(\.secondary)).lineLimit(6)
                }
                if details.shows(.preview), let preview = details.notes(for: card).first?.preview, !preview.isEmpty {
                    Text(preview).font(.subheadline).foregroundStyle(Color(\.secondary)).lineLimit(3)
                }
                let labels = details.labels(for: card)
                if !labels.isEmpty { FlowLayout { ForEach(labels, id: \.id) { Pill(symbol: $0.symbol, text: $0.text, strong: $0.strong) } } }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .tint(Color(\.accent)).padding(14).frame(minHeight: 48)
        .background(Color(\.raised), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color(\.line)))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// Writes a card or the name of a column. The text has the form of the file, so nothing in it is lost.
private struct CardSheet: View {
    @Bindable var state: BoardState
    let writing: BoardPages.Writing
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                TextField(tr("Text"), text: $state.draft, axis: .vertical).font(.body).focused($focused).padding(20)
            }
            .navigationTitle(writing.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { state.cancel(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(tr("Save")) { state.finish(); dismiss() } }
            }
        }
        .tint(Color(\.accent)).presentationDetents([.medium, .large]).interactiveDismissDisabled(!state.draft.isEmpty)
        .onAppear { focused = true }
    }
}

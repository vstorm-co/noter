import NoterCore
import SwiftUI

struct CardView: View {
    let item: CardItem
    let details: CardDetails
    var focused = false
    let onComplete: () -> Void
    @State private var hovered = false

    private var card: BoardCard { item.card }
    private var notes: [CardNote] { details.notes(for: card) }
    private func shows(_ field: CardField) -> Bool { details.fields.contains(field) }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            if shows(.checkbox) {
                Button(action: onComplete) {
                    Image(systemName: card.done ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14.5))
                        .foregroundStyle(Color(card.done ? \.secondary : \.ring))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 18, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.press)
                .accessibilityLabel(card.done ? tr("Mark as not done") : tr("Mark as done"))
            }
            VStack(alignment: .leading, spacing: 7) {
                CardText.text(card.name).font(.system(size: 13.5, weight: .medium)).lineSpacing(3)
                if shows(.description), !card.description.isEmpty {
                    CardText.text(card.description, isDescription: true).font(.system(size: 12.5)).lineSpacing(3).foregroundStyle(Color(\.secondary)).lineLimit(8)
                }
                if shows(.preview), let note = notes.first(where: { !$0.preview.isEmpty }) {
                    Text(note.preview).font(.system(size: 12.5)).lineSpacing(2).foregroundStyle(Color(\.secondary)).lineLimit(3)
                        .padding(.leading, 9).overlay(alignment: .leading) { Capsule().fill(Color(\.text).opacity(0.12)).frame(width: 2) }
                }
                let pills = pills
                if !pills.isEmpty {
                    FlowLayout(spacing: 5, lineSpacing: 5) { ForEach(pills, id: \.id) { Pill(symbol: $0.symbol, text: $0.text, strong: $0.strong) } }
                }
            }
            .tint(Color(\.accent))
            .opacity(card.done ? 0.55 : 1)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .cardSurface(outline: focused ? \.accent : hovered ? \.ring : \.line)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.12), value: hovered)
    }

    var pills: [CardDetails.Label] { details.labels(for: card) }
}

/// Chooses what the cards of this board show.
struct CardFieldsMenu: View {
    let model: AppModel
    let state: BoardState
    @AppStorage(Preference.columnWidth) private var columnWidth = BoardView.columnWidth

    /// Properties worth showing: the ones in use, and those already chosen.
    private var properties: [CardField] {
        let used = model.knownProperties.filter { $0.notes > 0 && $0.kind != .other }.prefix(10).map { CardField.note($0.name) }
        return used + state.details.fields.filter { if case .note = $0 { !used.contains($0) } else { false } }.sorted { $0.id < $1.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            group(tr("On the cards"), CardField.own)
            group(tr("From the linked note"), [.preview] + properties)
            Text(tr("Column width")).font(.system(size: 12, weight: .medium)).foregroundStyle(Color(\.secondary)).padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 4)
            Choice(label: tr("Column width"), value: $columnWidth, options: [(230, tr("Narrow")), (BoardView.columnWidth, tr("Normal")), (340, tr("Wide"))], wide: true)
                .padding(.horizontal, 8)
            if state.details.fields != CardField.usual {
                Button(tr("Usual set")) { state.show(CardField.usual) }.buttonStyle(MainButton(quiet: true)).padding(.top, 12).padding(.leading, 8)
            }
        }
        .padding(.vertical, 12).padding(.horizontal, 6).frame(width: 270)
    }

    @ViewBuilder private func group(_ title: String, _ fields: [CardField]) -> some View {
        Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Color(\.secondary)).padding(.horizontal, 10).padding(.top, title == tr("On the cards") ? 0 : 12).padding(.bottom, 2)
        ForEach(fields) { field in
            HStack(spacing: 10) {
                Image(systemName: field.symbol).font(.system(size: 12)).frame(width: 16).foregroundStyle(Color(\.secondary))
                Text(field.title).font(.system(size: 13.5)).lineLimit(1)
                Spacer(minLength: 8)
                Toggle(field.title, isOn: Binding(get: { state.details.fields.contains(field) }, set: { on in
                    state.show(on ? state.details.fields.union([field]) : state.details.fields.subtracting([field]))
                }))
                .toggleStyle(.switch).controlSize(.mini).labelsHidden()
            }
            .padding(.horizontal, 10).frame(height: 30)
        }
    }
}

import NoterCore
import SwiftUI

/// What a card shows apart from its name. The names are written in the file of the board.
enum CardField: Hashable, Identifiable {
    case checkbox, description, date, priority, tags, steps, preview
    /// A property of the linked note.
    case note(String)

    static let own: [Self] = [.checkbox, .description, .date, .priority, .tags, .steps]
    static let usual = Set(own)
    private static let notePrefix = "note."

    init?(_ name: String) {
        if name.hasPrefix(Self.notePrefix) { self = .note(String(name.dropFirst(Self.notePrefix.count))); return }
        guard let known = (Self.own + [.preview]).first(where: { $0.id == name }) else { return nil }
        self = known
    }

    var id: String {
        switch self {
        case .checkbox: "checkbox"
        case .description: "description"
        case .date: "date"
        case .priority: "priority"
        case .tags: "tags"
        case .steps: "steps"
        case .preview: "preview"
        case .note(let name): Self.notePrefix + name
        }
    }

    var title: String {
        switch self {
        case .checkbox: tr("Checkbox")
        case .description: tr("Description")
        case .date: tr("Date and repeating")
        case .priority: tr("Priority")
        case .tags: tr("Tags")
        case .steps: tr("Checklist progress")
        case .preview: tr("Beginning of the text")
        case .note(let name): Property.title(name, standard: nil)
        }
    }

    var symbol: String {
        switch self {
        case .checkbox: "checkmark.circle"
        case .description: "text.alignleft"
        case .date: "calendar"
        case .priority: "flag"
        case .tags: "number"
        case .steps: "checklist"
        case .preview: "doc.text"
        case .note: "tag"
        }
    }
}

/// What the cards of one board show, and the notes they are linked to.
struct CardDetails: Equatable {
    var fields = CardField.usual
    var notes: [String: CardNote] = [:]
}

struct CardView: View {
    let item: CardItem
    let details: CardDetails
    var focused = false
    let onComplete: () -> Void
    @State private var hovered = false

    private var card: BoardCard { item.card }
    private var notes: [CardNote] { card.links.compactMap { details.notes[$0] } }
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
                .buttonStyle(.plain)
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

    struct Label: Equatable {
        let id: String
        var symbol: String?
        let text: String
        var strong = false
    }

    var pills: [Label] {
        var result: [Label] = []
        if shows(.priority), let priority = card.priority {
            let names = [tr("Highest"), tr("High"), tr("Medium"), tr("Low"), tr("Lowest")]
            result.append(Label(id: "priority", symbol: priority < 3 ? "flag.fill" : "flag", text: names[Int(priority) - 1], strong: priority < 3 && !card.done))
        }
        if shows(.date), let due = card.due {
            result.append(Label(id: "date", symbol: card.repeats == nil ? "calendar" : "repeat", text: Day.label(due, time: card.time), strong: due <= Day.iso() && !card.done))
        }
        if shows(.steps), card.steps > 0 { result.append(Label(id: "steps", symbol: "checklist", text: "\(card.stepsDone)/\(card.steps)")) }
        if shows(.tags) { result += card.tags.map { Label(id: "#" + $0, text: "#" + $0) } }
        for property in notes.first?.properties ?? [] where shows(.note(property.standard ?? property.name)) {
            let value = property.values.map { property.kind == .date ? Day.label($0) : $0 }.joined(separator: ", ")
            guard !value.isEmpty else { continue }
            switch property.kind {
            case .checkbox: result.append(Label(id: "note." + property.name, symbol: value == "true" ? "checkmark.square" : "square", text: property.title))
            case .other: break
            default: result.append(Label(id: "note." + property.name, symbol: Property.symbol(property.kind, standard: property.standard), text: value))
            }
        }
        return result
    }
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

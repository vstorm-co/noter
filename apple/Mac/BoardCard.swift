import NoterCore
import SwiftUI

extension View {
    func cardSurface(outline: KeyPath<Theme.Type, NSColor> = \.line) -> some View { modifier(CardSurface(outline: outline)) }
}

private struct CardSurface: ViewModifier {
    let outline: KeyPath<Theme.Type, NSColor>
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        content.padding(.horizontal, 11).padding(.vertical, 10)
            // On a dark board a card is lighter than its column, on a light one it is white.
            .background(Color(scheme == .dark ? \.selection : \.content), in: shape)
            .overlay(shape.strokeBorder(Color(outline).opacity(0.8)))
            .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.05), radius: 2, y: 1)
            .contentShape(shape)
    }
}

/// Finds a note to link to a card.
struct NotePicker: View {
    let notes: [NoteSummary]
    let onPick: (NoteSummary) -> Void
    @State private var query = ""
    @FocusState private var focused: Bool

    var body: some View {
        let found = Array(notes.lazy.filter { query.isEmpty || $0.title.localizedStandardContains(query) }.prefix(8))
        VStack(alignment: .leading, spacing: 6) {
            TextField(tr("Find a note"), text: $query).textFieldStyle(.plain).font(.system(size: 13.5)).focused($focused)
                .padding(.horizontal, 10).frame(height: 32).background(Color(\.text).opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                .onSubmit { found.first.map(onPick) }
            ForEach(found, id: \.path) { note in
                Button { onPick(note) } label: {
                    Text(note.title).font(.system(size: 13.5)).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).frame(height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if found.isEmpty { Text(tr("No such note.")).font(.system(size: 13)).foregroundStyle(Color(\.secondary)).padding(.horizontal, 10).frame(height: 30) }
        }
        .padding(10).frame(width: 260)
        .onAppear { focused = true }
    }
}

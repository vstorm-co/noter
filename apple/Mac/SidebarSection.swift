import SwiftUI

/// What can be hidden in the sidebar. Its groups can also be folded.
nonisolated enum SidebarPart: Int, CaseIterable, Identifiable {
    case boards, folders, tags, graph, calendar, review
    var id: Int { rawValue }
    var name: String {
        switch self {
        case .boards: tr("Boards")
        case .folders: tr("Folders")
        case .tags: tr("Tags")
        case .graph: tr("Graph")
        case .calendar: tr("Calendar")
        case .review: tr("Review")
        }
    }
    var symbol: String {
        switch self {
        case .boards: "rectangle.split.3x1"
        case .folders: "folder"
        case .tags: "number"
        case .graph: "point.3.connected.trianglepath.dotted"
        case .calendar: "calendar"
        case .review: "checkmark.seal"
        }
    }
}

/// Kept in the preferences as one number.
nonisolated struct SidebarParts: OptionSet {
    var rawValue: Int

    subscript(part: SidebarPart) -> Bool {
        get { rawValue & 1 << part.rawValue != 0 }
        set { if newValue { rawValue |= 1 << part.rawValue } else { rawValue &= ~(1 << part.rawValue) } }
    }
}

struct SidebarSection<Content: View>: View {
    let part: SidebarPart
    /// The name of the button and what it does, for parts that can grow here.
    var add: (label: String, run: () -> Void)?
    @ViewBuilder let content: Content
    @AppStorage(Preference.foldedParts) private var folded = SidebarParts()
    @AppStorage(Preference.hiddenParts) private var hidden = SidebarParts()
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if !hidden[part] {
            VStack(alignment: .leading, spacing: 1) {
                header
                if !folded[part] { VStack(alignment: .leading, spacing: 1) { content }.transition(.opacity) }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: folded.rawValue)
            .padding(.top, 14)
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Button { folded[part].toggle() } label: {
                HStack(spacing: 5) {
                    Text(part.name).font(.system(size: 12, weight: .medium))
                    Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .bold))
                        .rotationEffect(.degrees(folded[part] ? 0 : 90)).opacity(hovered || folded[part] ? 1 : 0)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 9).frame(height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(part.name).accessibilityValue(folded[part] ? tr("Collapsed") : tr("Expanded"))
            if let add {
                Button { folded[part] = false; add.run() } label: {
                    Image(systemName: "plus").font(.system(size: 11, weight: .medium)).frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(add.label).accessibilityLabel(add.label)
            }
        }
        .foregroundStyle(Color(\.secondary))
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.12), value: hovered)
        .contextMenu { Button(tr("Hide “\(part.name)”")) { hidden[part] = true } }
    }
}

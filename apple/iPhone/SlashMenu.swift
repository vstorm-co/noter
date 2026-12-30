import SwiftUI
import UIKit

/// What `/` offers, beside the caret. The text view keeps the keyboard; this only shows what it would insert.
@Observable
final class SlashMenu {
    /// Where the `/` is, while the menu is open.
    private(set) var start: Int?
    private(set) var items: [Component] = []
    @ObservationIgnored var onPick: (Component) -> Void = { _ in }
    @ObservationIgnored private var all: [Component] = []
    @ObservationIgnored private(set) lazy var view: UIView = {
        let host = UIHostingController(rootView: SlashMenuView(menu: self))
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        return host.view
    }()

    static let row: CGFloat = 46
    private static let width: CGFloat = 300

    func open(at location: Int) {
        all = Component.all()
        (start, items) = (location, all)
    }

    func filter(_ typed: String) {
        items = all.filter { $0.matches(typed) }
        if items.isEmpty { close() }
    }

    func close() {
        guard start != nil else { return }
        start = nil
        view.removeFromSuperview()
    }

    /// Below the line of the caret, or above it when more of the list fits there.
    func place(beside line: CGRect, in parent: UIView, visible: CGRect) {
        let (below, above) = (visible.maxY - line.maxY - 14, line.minY - visible.minY - 14)
        let full = CGFloat(items.count) * Self.row + 12
        let isBelow = below >= min(full, 3 * Self.row) || below >= above
        let height = min(full, isBelow ? below : above, 5.5 * Self.row)
        let x = min(max(line.minX - 12, visible.minX + 8), visible.maxX - Self.width - 8)
        view.frame = CGRect(x: x, y: isBelow ? line.maxY + 6 : line.minY - 6 - height, width: Self.width, height: height)
        guard view.superview == nil else { return }
        parent.addSubview(view)
        view.alpha = 0
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.12) { self.view.alpha = 1 }
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }
}

private struct SlashMenuView: View {
    let menu: SlashMenu

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(menu.items) { item in
                    Button { menu.onPick(item) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: item.symbol).frame(width: 24).foregroundStyle(Color(\.secondary)).accessibilityHidden(true)
                            Text(item.title).lineLimit(1)
                            Spacer(minLength: 8)
                            Text("/" + item.id).font(.footnote).foregroundStyle(Color(\.secondary)).accessibilityHidden(true)
                        }
                        .padding(.horizontal, 14).frame(height: SlashMenu.row).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 6)
        }
        .scrollIndicators(.never).foregroundStyle(Color(\.text)).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .glass(in: RoundedRectangle(cornerRadius: 22, style: .continuous), solid: true)
        .accessibilityLabel(tr("Insert"))
    }
}

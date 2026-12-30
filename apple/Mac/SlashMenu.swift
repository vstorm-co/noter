import AppKit
import SwiftUI

/// The menu under the caret. The text view keeps the keyboard; this only shows what it would insert.
@Observable
final class SlashMenu {
    /// Where the `/` is, while the menu is open.
    private(set) var start: Int?
    private(set) var items: [Component] = []
    private(set) var selected = 0
    @ObservationIgnored var onPick: (Component) -> Void = { _ in }
    @ObservationIgnored private var all: [Component] = []
    @ObservationIgnored private var host: NSView?

    static let row: CGFloat = 36
    static let width: CGFloat = 290
    var height: CGFloat { CGFloat(min(items.count, 8)) * Self.row + 12 }

    func open(at location: Int) {
        all = Component.all()
        (start, items, selected) = (location, all, 0)
    }

    func filter(_ typed: String) {
        let found = all.filter { $0.matches(typed) }
        guard !found.isEmpty else { return close() }
        guard found.map(\.id) != items.map(\.id) else { return }
        (items, selected) = (found, 0)
    }

    func close() {
        guard start != nil else { return }
        start = nil
        host?.isHidden = true
    }

    func move(_ step: Int) {
        select((selected + step + items.count) % items.count)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: items[selected].title, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    func select(_ index: Int) { selected = index }

    /// Built ahead and kept, because building it takes longer than a frame.
    func prepare(in parent: NSView) {
        guard host == nil else { return }
        if items.isEmpty { items = Component.all() }
        let view = NSHostingView(rootView: SlashMenuView(menu: self))
        view.sizingOptions = []
        view.frame = NSRect(x: 0, y: 0, width: Self.width, height: height)
        view.isHidden = true
        parent.addSubview(view)
        view.layoutSubtreeIfNeeded()
        host = view
    }

    /// Below the caret, or above it when the window ends too soon.
    func place(beside caret: NSRect, in parent: NSView, visible: NSRect) {
        let above = caret.maxY + 6 + height > visible.maxY - 8 && caret.minY - 6 - height > visible.minY
        let x = min(max(caret.minX - 12, visible.minX + 8), visible.maxX - Self.width - 8)
        let frame = NSRect(x: x, y: above ? caret.minY - 6 - height : caret.maxY + 6, width: Self.width, height: height)
        prepare(in: parent)
        guard let view = host else { return }
        view.frame = frame
        guard view.isHidden else { return }
        view.isHidden = false
        view.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.12
            view.animator().alphaValue = 1
        }
    }
}

private struct SlashMenuView: View {
    let menu: SlashMenu

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(menu.items.enumerated()), id: \.element.id) { index, item in
                        Button { menu.onPick(item) } label: { row(item, isSelected: index == menu.selected) }
                            .buttonStyle(.plain)
                            .onContinuousHover { if case .active = $0, menu.selected != index { menu.select(index) } }
                            .accessibilityAddTraits(index == menu.selected ? .isSelected : [])
                    }
                }
                .padding(6)
            }
            .scrollIndicators(.never)
            .onChange(of: menu.selected) { _, index in
                if menu.items.indices.contains(index) { scroll.scrollTo(menu.items[index].id) }
            }
        }
        .floating(in: RoundedRectangle(cornerRadius: 14))
        .accessibilityLabel(tr("Insert"))
    }

    private func row(_ item: Component, isSelected: Bool) -> some View {
        HStack(spacing: 11) {
            Image(systemName: item.symbol).font(.system(size: 13.5)).frame(width: 20).foregroundStyle(Color(\.secondary))
            Text(item.title).font(.system(size: 14))
            Spacer()
            Text("/" + item.id).font(.system(size: 12.5)).foregroundStyle(Color(\.secondary))
        }
        .padding(.horizontal, 10).frame(height: SlashMenu.row)
        .background(Color(\.text).opacity(isSelected ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 9))
        .contentShape(Rectangle())
    }
}

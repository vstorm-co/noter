import AppKit
import SwiftUI

/// A piece of Markdown that can be picked after typing `/`.
struct Component: Identifiable {
    enum Insert {
        /// Turns the current line into something else, keeping its text.
        case line(String)
        /// Lines of their own; `select` is the part to type over, or the place of the caret.
        case block(String, select: NSRange)
        case text(String)
        case link
        case file
        /// Records into the open note.
        case recording
    }

    let title: String
    let symbol: String
    /// The first word is the one shown in the menu.
    let words: [String]
    let insert: Insert
    var id: String { words[0] }

    static func all(now: Date = .now) -> [Self] {
        func due(_ days: Int) -> Insert {
            let date = Calendar.current.date(byAdding: .day, value: days, to: now) ?? now
            return .text("📅 " + date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()) + " ")
        }
        let column = tr("Column")
        return [
            Self(title: tr("Task"), symbol: "checkmark.circle", words: ["task", "zadanie", "todo", "checkbox"], insert: .line("- [ ] ")),
            Self(title: tr("List"), symbol: "list.bullet", words: ["list", "lista", "bullet", "punkt"], insert: .line("- ")),
            Self(title: tr("Numbered list"), symbol: "list.number", words: ["number", "numerowana", "1", "ol"], insert: .line("1. ")),
            Self(title: tr("Heading 1"), symbol: "textformat.size.larger", words: ["h1", "nagłówek 1", "heading 1"], insert: .line("# ")),
            Self(title: tr("Heading 2"), symbol: "textformat.size", words: ["h2", "nagłówek 2", "heading 2"], insert: .line("## ")),
            Self(title: tr("Heading 3"), symbol: "textformat.size.smaller", words: ["h3", "nagłówek 3", "heading 3"], insert: .line("### ")),
            Self(title: tr("Quote"), symbol: "text.quote", words: ["quote", "cytat"], insert: .line("> ")),
            Self(title: tr("Callout"), symbol: "exclamationmark.bubble", words: ["note", "uwaga", "callout"], insert: .line("> [!note] ")),
            Self(title: tr("Code"), symbol: "chevron.left.forwardslash.chevron.right", words: ["code", "kod"], insert: .block("```\n\n```", select: NSRange(location: 4, length: 0))),
            Self(title: tr("Table"), symbol: "tablecells", words: ["table", "tabela"], insert: .block("| \(column) | \(column) |\n| --- | --- |\n|  |  |", select: NSRange(location: 2, length: column.utf16.count))),
            Self(title: tr("Divider"), symbol: "minus", words: ["line", "linia", "divider", "hr"], insert: .block("***\n", select: NSRange(location: 4, length: 0))),
            Self(title: tr("Due today"), symbol: "calendar", words: ["today", "dziś", "termin dziś"], insert: due(0)),
            Self(title: tr("Due tomorrow"), symbol: "calendar.badge.clock", words: ["tomorrow", "jutro", "termin jutro"], insert: due(1)),
            Self(title: tr("Link to a note"), symbol: "link", words: ["link", "notatka"], insert: .link),
            Self(title: tr("Picture or file"), symbol: "photo", words: ["image", "zdjęcie", "obraz", "plik", "pdf", "file"], insert: .file),
            Self(title: tr("Recording"), symbol: "record.circle", words: ["record", "nagraj", "nagranie"], insert: .recording),
        ]
    }

    private static func plain(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "ł", with: "l").folding(options: .diacriticInsensitive, locale: nil)
    }

    func matches(_ typed: String) -> Bool { words.contains { Self.plain($0).hasPrefix(Self.plain(typed)) } }
    func isCalled(_ typed: String) -> Bool { words.contains { Self.plain($0) == Self.plain(typed) } }
}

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
                            .buttonStyle(.press)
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

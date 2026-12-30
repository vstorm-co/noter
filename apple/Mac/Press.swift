import SwiftUI

/// What a button does under the finger: it gives way at once and comes back softly.
struct PressStyle: ButtonStyle {
    /// Wide rows move less, so that their edges do not jump.
    var scale = 0.98
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.72 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
            .animation(configuration.isPressed ? .easeOut(duration: 0.06) : .spring(duration: 0.32, bounce: 0.3), value: configuration.isPressed)
    }
}

/// A sign alone, in a round surface under the pointer. The whole surface takes the click, which `.plain` does not give to
/// a menu: there only the sign itself does.
struct IconStyle: ButtonStyle {
    var active = false

    func makeBody(configuration: Configuration) -> some View { Surface(configuration: configuration, active: active) }

    private struct Surface: View {
        let configuration: Configuration
        let active: Bool
        @State private var hovered = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let pressed = configuration.isPressed
            configuration.label
                .scaleEffect(pressed && !reduceMotion ? 0.86 : 1)
                .background(Color(\.text).opacity(pressed ? 0.17 : active ? 0.13 : hovered && enabled ? 0.07 : 0), in: Capsule())
                .contentShape(Capsule())
                .opacity(enabled ? 1 : 0.4)
                .onHover { hovered = $0 }
                .animation(.easeOut(duration: 0.12), value: hovered)
                .animation(.easeOut(duration: 0.12), value: active)
                .animation(pressed ? .easeOut(duration: 0.06) : .spring(duration: 0.35, bounce: 0.4), value: pressed)
        }
    }
}

extension ButtonStyle where Self == PressStyle { static var press: PressStyle { PressStyle() } }
extension ButtonStyle where Self == IconStyle { static var icon: IconStyle { IconStyle() } }

/// A swipe to the side with two fingers, for pages that follow one another in time.
private struct Swipe: NSViewRepresentable {
    let action: (Int) -> Void

    func makeNSView(context: Context) -> Listener { Listener() }
    func updateNSView(_ view: Listener, context: Context) { view.action = action }
    static func dismantleNSView(_ view: Listener, coordinator: ()) { view.stop() }

    final class Listener: NSView {
        var action: (Int) -> Void = { _ in }
        private var monitor: Any?
        private var moved = CGSize.zero
        private var fired = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                self?.follow(event)
                return event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func follow(_ event: NSEvent) {
            guard event.window === window, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            if event.phase == .began { (moved, fired) = (.zero, false) }
            // One swipe is one step, however long it goes on by itself.
            guard event.phase == .changed, !fired else { return }
            moved = CGSize(width: moved.width + event.scrollingDeltaX, height: moved.height + event.scrollingDeltaY)
            guard abs(moved.width) > 70, abs(moved.width) > abs(moved.height) * 2 else { return }
            fired = true
            action(moved.width > 0 ? -1 : 1)
        }
    }
}

extension View {
    /// `action` gets −1 for the earlier page and 1 for the later one.
    func onSwipe(_ action: @escaping (Int) -> Void) -> some View { background(Swipe(action: action)) }
}

/// Widths of the parts of the window. The note keeps its room; the others give way in turn.
struct PaneWidths: Equatable {
    static let content = 380.0
    static let sidebarRange = 186.0...336.0
    static let listRange = 210.0...420.0
    static let sideRange = 320.0...760.0

    /// Nil when it is hidden or has no room.
    var sidebar: Double?
    var list: Double?
    var side: Double?

    static func fit(_ total: Double, sidebar: Double?, list: Double?, side: Double?) -> Self {
        var widths = Self(sidebar: sidebar, list: list, side: side)
        var missing: Double { content + (widths.sidebar ?? 0) + (widths.list ?? 0) + (widths.side ?? 0) - total }
        func narrow(_ part: WritableKeyPath<Self, Double?>, to least: Double) {
            if missing > 0, let width = widths[keyPath: part] { widths[keyPath: part] = max(min(width, least), width - missing) }
        }
        narrow(\.side, to: sideRange.lowerBound)
        narrow(\.list, to: listRange.lowerBound)
        narrow(\.sidebar, to: sidebarRange.lowerBound)
        if missing > 0, widths.side != nil { widths.list = nil }
        if missing > 0 { widths.sidebar = nil }
        return widths
    }
}

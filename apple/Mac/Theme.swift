import AppKit
import SwiftUI

enum GlassLevel: Int, CaseIterable, Identifiable {
    case off, sidebar, buttons, window
    var id: Int { rawValue }
    var name: String {
        switch self {
        case .off: tr("Off")
        case .sidebar: tr("Sidebar")
        case .buttons: tr("Sidebar and buttons")
        case .window: tr("Whole window")
        }
    }
}

extension Preference {
    static let glass = "glassLevel"
    static let transparency = "glassTransparency"
    static let vault = "vaultPath"
    static let lineWidth = "lineWidth"
    static let columnWidth = "columnWidth"
    static let hiddenParts = "sidebarHidden"
    static let foldedParts = "sidebarFolded"
    static let similarNotes = "similarNotes"
    static let sidebarShown = "sidebarShown"
    static let sidebarCounts = "sidebarCounts"
}

extension EnvironmentValues {
    /// Room at the start of a header for the window buttons, when no sidebar stands under them.
    @Entry var windowButtons: CGFloat = 0
}

/// The glass settings together with the system's Reduce Transparency.
struct GlassSettings: DynamicProperty {
    @AppStorage(Preference.glass) private var level = GlassLevel.buttons.rawValue
    @AppStorage(Preference.transparency) private var transparency = 0.7
    @Environment(\.accessibilityReduceTransparency) private var reduce

    func covers(_ part: GlassLevel) -> Bool { level >= part.rawValue && !reduce }

    // How much of its own colour a surface keeps. Text needs contrast on any wallpaper, so it is never zero,
    // and it stays higher under the text of a note.
    var sidebarTint: Double { 1 - transparency * 0.85 }
    var paneTint: Double { 1 - transparency * 0.65 }
    var buttonTint: Double { (1 - transparency) * 0.6 }
}

/// The system blur of whatever is behind the window. Glass itself is only known to show what is inside the window.
private struct Blur: NSViewRepresentable {
    let material: NSVisualEffectView.Material

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

struct PaneBackground: View {
    let color: KeyPath<Theme.Type, NSColor>
    let from: GlassLevel
    private var glass = GlassSettings()

    init(color: KeyPath<Theme.Type, NSColor>, from: GlassLevel) { (self.color, self.from) = (color, from) }

    var body: some View {
        if glass.covers(from) {
            ZStack { Blur(material: .underWindowBackground); Color(color).opacity(glass.paneTint) }.ignoresSafeArea()
        } else {
            Color(color).ignoresSafeArea()
        }
    }
}

/// A sheet of glass floating inside the window, with the desktop showing through it.
private struct SidebarPanel: ViewModifier {
    private static let inset: CGFloat = 8
    private var glass = GlassSettings()

    /// Follows the corner of the window, which is rounder since macOS 26.
    private var shape: RoundedRectangle {
        if #available(macOS 26, *) { RoundedRectangle(cornerRadius: 18, style: .continuous) } else { RoundedRectangle(cornerRadius: 10, style: .continuous) }
    }

    func body(content: Content) -> some View {
        content.clipShape(shape)
            .background { surface }
            .padding(Self.inset)
            .background { backdrop.ignoresSafeArea() }
    }

    @ViewBuilder private var surface: some View {
        if !glass.covers(.sidebar) {
            shape.fill(Color(\.sidebar)).overlay(shape.strokeBorder(Color(\.line)))
        } else if #available(macOS 26, *) {
            Color.clear.glassEffect(.regular, in: shape)
        } else {
            shape.strokeBorder(Color(\.text).opacity(0.1))
        }
    }

    @ViewBuilder private var backdrop: some View {
        if !glass.covers(.sidebar) {
            Color(\.content)
        } else {
            ZStack {
                if glass.covers(.window) {
                    PaneBackground(color: \.content, from: .window)
                } else {
                    Blur(material: .sidebar)
                    Around(shape: shape, inset: Self.inset).fill(Color(\.content), style: FillStyle(eoFill: true))
                }
                shape.fill(Color(\.sidebar).opacity(glass.sidebarTint)).padding(Self.inset)
            }
        }
    }

    /// Everything but the panel, so that nothing opaque lies under the glass.
    private struct Around: Shape {
        let shape: RoundedRectangle
        let inset: CGFloat
        nonisolated func path(in rect: CGRect) -> Path {
            var path = Path(rect)
            path.addPath(shape.path(in: rect.insetBy(dx: inset, dy: inset)))
            return path
        }
    }
}

private struct FloatingSurface<S: Shape>: ViewModifier {
    let shape: S
    private var glass = GlassSettings()

    init(shape: S) { self.shape = shape }

    func body(content: Content) -> some View {
        if !glass.covers(.buttons) {
            content.background(Color(\.content), in: shape)
                .overlay(shape.stroke(Color(\.line)))
                .shadow(color: .black.opacity(0.1), radius: 8, y: 2)
        } else if #available(macOS 26, *) {
            content.glassEffect(.regular.tint(Color(\.content).opacity(glass.buttonTint)), in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
                .overlay(shape.stroke(Color(\.line)))
                .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        }
    }
}

/// For a small window over other apps. Glass only shows what is inside its own window, so here it would be dull grey.
private struct OverWindows<S: InsettableShape>: ViewModifier {
    let shape: S
    private var glass = GlassSettings()

    init(shape: S) { self.shape = shape }

    func body(content: Content) -> some View {
        content.background { if glass.covers(.buttons) { ZStack { Blur(material: .popover); Color(\.content).opacity(0.55) } } else { Color(\.content) } }
            .clipShape(shape).overlay(shape.strokeBorder(Color(\.text).opacity(0.12)))
            .background { shape.fill(.black.opacity(0.001)).shadow(color: .black.opacity(0.28), radius: 18, y: 8) }
    }
}

extension View {
    func overWindows(in shape: some InsettableShape) -> some View { modifier(OverWindows(shape: shape)) }
    func floating(in shape: some Shape = Capsule()) -> some View { modifier(FloatingSurface(shape: shape)) }
    func sidebarPanel() -> some View { modifier(SidebarPanel()) }
}

/// Floating groups side by side. Glass cannot show other glass, so the system has to draw them together.
struct FloatingGroups<Content: View>: View {
    /// The groups touch and flow into one shape.
    var joined = false
    @ViewBuilder let content: Content

    var body: some View {
        // Less than the space between the groups, or they would melt into one.
        if #available(macOS 26, *) { GlassEffectContainer(spacing: joined ? 12 : 4) { content } } else { content }
    }
}

/// Moves the window buttons down, so that they sit inside the sidebar panel.
///
/// An empty toolbar would do the same, but on macOS 26 it puts a layer of the system over the top of every list, and that
/// layer takes the clicks from the buttons drawn there.
struct TallTitleBar: NSViewRepresentable {
    static let height: CGFloat = 52
    static let leading: CGFloat = 19

    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        private var placing = false
        private var waiting = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window, let close = window.standardWindowButton(.closeButton), let bar = close.superview?.superview else { return }
            window.titlebarSeparatorStyle = .none
            // The system puts them back when the window changes its size, title or screen.
            for view in [close, bar] {
                view.postsFrameChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.frameDidChangeNotification, object: view)
            }
            NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSWindow.didExitFullScreenNotification, object: window)
            moved()
        }

        /// The system may be in the middle of its own layout and finish it after this, so they are placed once more
        /// before the window is drawn.
        @objc private func moved() {
            guard !placing else { return }
            place()
            guard !waiting else { return }
            waiting = true
            RunLoop.main.perform(inModes: [.common]) { [weak self] in
                MainActor.assumeIsolated {
                    self?.waiting = false
                    self?.place()
                }
            }
        }

        private func place() {
            // In full screen the bar belongs to the system and slides in from the top.
            guard let window, !window.styleMask.contains(.fullScreen),
                  let close = window.standardWindowButton(.closeButton), let bar = close.superview?.superview, let frame = bar.superview else { return }
            placing = true
            defer { placing = false }
            bar.frame = NSRect(x: 0, y: frame.bounds.height - TallTitleBar.height, width: frame.bounds.width, height: TallTitleBar.height)
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap(window.standardWindowButton)
            let step = buttons.count > 1 ? buttons[1].frame.minX - buttons[0].frame.minX : 0
            for (index, button) in buttons.enumerated() {
                button.setFrameOrigin(NSPoint(x: TallTitleBar.leading + CGFloat(index) * step, y: ((TallTitleBar.height - button.frame.height) / 2).rounded()))
            }
        }
    }
}

struct IconButton: View {
    let symbol: String
    let label: String
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14.5)).frame(width: 34, height: 34).contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(IconStyle(active: active))
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

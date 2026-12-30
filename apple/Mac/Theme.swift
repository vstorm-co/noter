import AppKit
import SwiftUI

/// Neutral greys and one blue accent. Red is reserved for recording and the current time.
nonisolated enum Theme {
    static let content = dynamic(0xFFFFFF, 0x17181A)
    static let sidebar = dynamic(0xF6F6F7, 0x1D1E21)
    static let panel = dynamic(0xF7F7F8, 0x121315)
    static let block = dynamic(0xF4F4F6, 0x212225)
    static let text = dynamic(0x17181A, 0xECECEE)
    static let secondary = dynamic(0x55585F, 0xB4B7BD)
    static let ring = dynamic(0xB4B7BD, 0x6B6E75)
    static let line = dynamic(0xE8E8EB, 0x2B2C30)
    static let selection = dynamic(0xE9E9EC, 0x2C2D31)
    /// The chosen part of a switch, above its track.
    static let raised = dynamic(0xFFFFFF, 0x3D3F45)
    static let accent = dynamic(0x2559D6, 0x8FB0FF)
    static let added = dynamic(0xE4EDFF, 0x20304D)
    static let removed = dynamic(0xF0F0F1, 0x26272A)

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark) : rgb(light) }
    }

    private static func rgb(_ hex: UInt32) -> NSColor {
        let part = { (shift: UInt32) in CGFloat((hex >> shift) & 0xFF) / 255 }
        return NSColor(srgbRed: part(16), green: part(8), blue: part(0), alpha: 1)
    }
}

extension Color {
    init(_ color: KeyPath<Theme.Type, NSColor>) { self.init(nsColor: Theme.self[keyPath: color]) }
}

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

enum Preference {
    static let glass = "glassLevel"
    static let transparency = "glassTransparency"
    static let appearance = "appearance"
    static let vault = "vaultPath"
    static let textSize = "textSize"
    static let lineWidth = "lineWidth"
    static let standardProperties = "standardProperties"
    static let columnWidth = "columnWidth"
    static let hiddenParts = "sidebarHidden"
    static let foldedParts = "sidebarFolded"
    static let sidebarShown = "sidebarShown"
    static let sidebarCounts = "sidebarCounts"

    static func colorScheme(_ appearance: String) -> ColorScheme? {
        appearance == "light" ? .light : appearance == "dark" ? .dark : nil
    }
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

extension View {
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

/// An empty toolbar: it makes the title bar tall enough for the window buttons to sit inside the sidebar panel.
struct TallTitleBar: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            window.toolbar = NSToolbar()
            window.toolbarStyle = .unified
            window.titlebarSeparatorStyle = .none
            // In full screen it would be an empty bar over the notes.
            NotificationCenter.default.addObserver(self, selector: #selector(hide), name: NSWindow.willEnterFullScreenNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(show), name: NSWindow.willExitFullScreenNotification, object: window)
        }

        @objc private func hide() { window?.toolbar?.isVisible = false }
        @objc private func show() { window?.toolbar?.isVisible = true }
    }
}

struct IconButton: View {
    let symbol: String
    let label: String
    var active = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14.5, weight: .regular))
                .frame(width: 34, height: 34)
                .background(Color(\.text).opacity(active ? 0.13 : hovered ? 0.07 : 0), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.12), value: hovered)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

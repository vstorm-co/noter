import AppKit
import SwiftUI

/// Lets the buttons of the screen move the canvas.
final class GraphControl {
    fileprivate weak var canvas: GraphCanvas?
    func zoom(by factor: Double) { canvas?.zoom(by: factor) }
    func fit() { canvas?.fit() }
}

struct GraphCanvasView: NSViewRepresentable {
    let scene: GraphScene
    let query: String
    /// The note that is open.
    let current: String?
    let control: GraphControl
    let onOpen: (GraphScene.Node) -> Void

    func makeNSView(context: Context) -> GraphCanvas {
        let view = GraphCanvas()
        control.canvas = view
        return view
    }

    func updateNSView(_ view: GraphCanvas, context: Context) {
        view.onOpen = onOpen
        view.calmly = context.environment.accessibilityReduceMotion
        view.show(scene, query: query, current: current)
    }

    static func dismantleNSView(_ view: GraphCanvas, coordinator: ()) { view.stop() }
}

/// Shows the graph and follows the pointer. It redraws only while something moves.
final class GraphCanvas: NSView {
    var onOpen: (GraphScene.Node) -> Void = { _ in }
    var calmly = false
    private let drawing = GraphDrawing()
    private var grabbed: (index: Int?, start: NSPoint, moved: Bool)?
    private var link: CADisplayLink?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func show(_ scene: GraphScene, query: String, current: String?) {
        drawing.onChange = { [weak self] in self?.needsDisplay = true }
        drawing.show(scene, query: query, current: current, calmly: calmly) { [weak self] in
            guard let self else { return }
            grabbed = nil
            if !calmly { run() }
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(tr("Graph: \(scene.nodes.count) notes, \(scene.links.count) links"))
    }

    func stop() {
        drawing.stop()
        link?.invalidate()
        link = nil
    }

    func fit() { drawing.fit() }
    func zoom(by factor: Double) { drawing.zoom(by: factor) }

    // MARK: Movement

    private func run() {
        guard link == nil, window != nil else { return }
        link = displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func tick() {
        guard !drawing.step() else { return }
        link?.invalidate()
        link = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stop() } else if !calmly { run() }
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        drawing.bounds = bounds
    }

    override func draw(_ dirtyRect: NSRect) {
        if let context = NSGraphicsContext.current?.cgContext { drawing.draw(in: context) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    private func node(at point: NSPoint) -> Int? { drawing.node(at: point, reach: 8) }

    override func mouseMoved(with event: NSEvent) {
        drawing.touched = node(at: convert(event.locationInWindow, from: nil))
        (drawing.touched == nil ? NSCursor.arrow : .pointingHand).set()
    }

    override func mouseExited(with event: NSEvent) {
        if grabbed == nil { drawing.touched = nil }
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        window?.makeFirstResponder(nil)
        drawing.touched = node(at: point)
        grabbed = (drawing.touched, point, false)
        if event.clickCount == 2, drawing.touched == nil { fit() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grabbed else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard grabbed.moved || hypot(point.x - grabbed.start.x, point.y - grabbed.start.y) > 3 else { return }
        self.grabbed?.moved = true
        if let index = grabbed.index {
            drawing.hold(index, at: point)
            if calmly { _ = drawing.step() } else { run() }
        } else {
            drawing.pan(by: CGSize(width: event.deltaX, height: event.deltaY))
            NSCursor.closedHand.set()
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { grabbed = nil }
        drawing.layout.held = nil
        if let grabbed, !grabbed.moved, let index = grabbed.index, drawing.scene.nodes.indices.contains(index) { onOpen(drawing.scene.nodes[index]) }
        mouseMoved(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command) || !event.hasPreciseScrollingDeltas {
            // The wheel of a mouse has no sideways movement, so it zooms.
            drawing.zoom(by: exp(Double(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.01 : 0.08)), at: point)
        } else {
            drawing.pan(by: CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY))
        }
    }

    override func magnify(with event: NSEvent) { drawing.zoom(by: 1 + Double(event.magnification), at: convert(event.locationInWindow, from: nil)) }
}

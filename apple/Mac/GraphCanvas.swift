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

/// Draws the graph and follows the pointer. It redraws only while something moves.
final class GraphCanvas: NSView {
    private static let zooms = 0.08...4.0
    private static let labelLimit = 140

    var onOpen: (GraphScene.Node) -> Void = { _ in }
    var calmly = false
    private var scene = GraphScene()
    private var layout = GraphLayout()
    private var neighbours: [Set<Int>] = []
    private var labels: [(text: NSAttributedString, size: NSSize)] = []
    /// The most linked first: they get their labels before others.
    private var order: [Int] = []
    private var matching: Set<Int>?
    private var query = ""
    private var current: String?
    private var hovered: Int? { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var grabbed: (index: Int?, start: NSPoint, moved: Bool)?
    private var scale = 1.0
    private var offset = SIMD2<Double>.zero
    /// The view keeps everything in sight until the user moves it.
    private var fits = true
    private var link: CADisplayLink?
    private var loading: Task<Void, Never>?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func show(_ scene: GraphScene, query: String, current: String?) {
        if scene != self.scene { replace(scene) }
        if query != self.query || current != self.current {
            (self.query, self.current) = (query, current)
            match()
        }
    }

    func stop() {
        loading?.cancel()
        link?.invalidate()
        link = nil
    }

    private func replace(_ scene: GraphScene) {
        self.scene = scene
        loading?.cancel()
        let (old, calmly) = (layout, calmly)
        loading = Task { [weak self] in
            // Most of the way is made out of sight, so that the graph does not explode on the screen.
            let layout = await Task.detached(priority: .userInitiated) {
                var layout = old
                layout.show(scene)
                layout.settle(to: calmly ? 0.005 : 0.06)
                return layout
            }.value
            guard !Task.isCancelled, let self, self.scene == scene else { return }
            self.layout = layout
            self.neighbours = Array(repeating: [], count: scene.nodes.count)
            for link in scene.links { self.neighbours[link.from].insert(link.to); self.neighbours[link.to].insert(link.from) }
            self.order = scene.nodes.indices.sorted { scene.nodes[$0].degree > scene.nodes[$1].degree }
            (self.hovered, self.grabbed) = (nil, nil)
            self.write()
            self.match()
            if self.fits { self.fit() }
            if !calmly { self.run() }
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(tr("Graph: \(scene.nodes.count) notes, \(scene.links.count) links"))
    }

    private func write() {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        labels = scene.nodes.map { node in
            let title = node.title.count > 34 ? node.title.prefix(33) + "…" : node.title
            let color = node.kind == .missing || node.kind == .tag ? Theme.secondary : Theme.text
            let text = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: node.degree > 5 ? .medium : .regular), .foregroundColor: color, .paragraphStyle: style])
            return (text, text.size())
        }
    }

    private func match() {
        let words = query.split(separator: " ")
        matching = words.isEmpty ? nil : Set(scene.nodes.indices.filter { index in words.allSatisfy { scene.nodes[index].title.localizedStandardContains($0) } })
        needsDisplay = true
    }

    // MARK: Movement

    private func run() {
        guard link == nil, window != nil else { return }
        link = displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func tick() {
        guard layout.positions.count == scene.nodes.count, !layout.isCalm else {
            link?.invalidate()
            link = nil
            return
        }
        layout.step()
        if fits { fit() }
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stop() } else if !calmly { run() }
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        if fits { fit() }
        needsDisplay = true
    }

    func fit() {
        fits = true
        needsDisplay = true
        guard let first = layout.positions.first, bounds.width > 0 else { return }
        var (low, high) = (first, first)
        for place in layout.positions { low = pointwiseMin(low, place); high = pointwiseMax(high, place) }
        let room = SIMD2(Double(bounds.width) - 140, Double(bounds.height) - 130)
        let size = pointwiseMax(high - low, SIMD2(repeating: 1))
        scale = min(max((room / size).min(), Self.zooms.lowerBound), 1.5)
        offset = SIMD2(Double(bounds.midX), Double(bounds.midY) + 16) - (low + high) / 2 * scale
    }

    func zoom(by factor: Double, at point: NSPoint? = nil) {
        fits = false
        let new = min(max(scale * factor, Self.zooms.lowerBound), Self.zooms.upperBound)
        let anchor = point.map { SIMD2(Double($0.x), Double($0.y)) } ?? SIMD2(Double(bounds.midX), Double(bounds.midY))
        offset = anchor - (anchor - offset) * (new / scale)
        scale = new
        needsDisplay = true
    }

    // MARK: Drawing

    private func place(_ index: Int) -> NSPoint {
        let point = layout.positions[index] * scale + offset
        return NSPoint(x: point.x, y: point.y)
    }

    /// Circles grow slower than distances, so that they do not cover the picture.
    private func radius(_ index: Int) -> Double { max(scene.nodes[index].radius * min(scale.squareRoot(), 1.5), 1.6) }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, layout.positions.count == scene.nodes.count, labels.count == scene.nodes.count else { return }
        let lit = hovered.map { neighbours[$0].union([$0]) } ?? matching
        drawLinks(in: context, dim: lit != nil)
        let view = bounds.insetBy(dx: -30, dy: -30)
        let seen = order.filter { view.contains(place($0)) }
        for index in seen.reversed() { drawNode(index, dim: lit.map { !$0.contains(index) } ?? false, in: context) }
        drawLabels(seen, lit: lit)
    }

    private func drawLinks(in context: CGContext, dim: Bool) {
        let (all, near) = (CGMutablePath(), CGMutablePath())
        for link in scene.links {
            let path = link.from == hovered || link.to == hovered ? near : all
            path.move(to: place(link.from))
            path.addLine(to: place(link.to))
        }
        context.setLineWidth(min(max(scale, 0.5), 1.2))
        context.setStrokeColor(Theme.ring.withAlphaComponent(dim ? 0.16 : 0.5).cgColor)
        context.addPath(all)
        context.strokePath()
        context.setStrokeColor(Theme.accent.withAlphaComponent(0.75).cgColor)
        context.addPath(near)
        context.strokePath()
    }

    private func drawNode(_ index: Int, dim: Bool, in context: CGContext) {
        let (node, center, radius) = (scene.nodes[index], place(index), radius(index))
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        let strong = index == hovered || node.id == current
        let color = (strong ? Theme.accent : node.kind == .tag ? Theme.ring : Theme.secondary).withAlphaComponent(dim ? 0.2 : 1)
        let shape = node.kind == .board ? CGPath(roundedRect: rect, cornerWidth: radius * 0.5, cornerHeight: radius * 0.5, transform: nil) : CGPath(ellipseIn: rect, transform: nil)
        // The background hides the lines under a hollow or a faint circle.
        context.setFillColor(Theme.content.cgColor)
        context.addPath(shape)
        context.fillPath()
        context.addPath(shape)
        if node.kind == .missing {
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(1.3)
            context.strokePath()
        } else {
            context.setFillColor(color.cgColor)
            context.fillPath()
        }
        if node.id == current {
            context.setStrokeColor(Theme.accent.withAlphaComponent(0.35).cgColor)
            context.setLineWidth(3)
            context.strokeEllipse(in: rect.insetBy(dx: -4, dy: -4))
        }
    }

    private func drawLabels(_ seen: [Int], lit: Set<Int>?) {
        var taken: [NSRect] = []
        let first = lit.map { lit in seen.filter { $0 == hovered } + seen.filter { $0 != hovered && lit.contains($0) } } ?? seen
        for index in first {
            guard taken.count < Self.labelLimit else { break }
            // From afar only the most linked notes are named.
            guard lit != nil || scene.nodes[index].id == current || scene.nodes[index].radius * scale > 4.2 else { continue }
            let (center, size) = (place(index), labels[index].size)
            let rect = NSRect(x: center.x - size.width / 2, y: center.y + radius(index) + 4, width: size.width, height: size.height)
            guard index == hovered || !taken.contains(where: { $0.intersects(rect.insetBy(dx: -4, dy: -1)) }) else { continue }
            taken.append(rect)
            labels[index].text.draw(in: rect)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // MARK: Pointer

    private func node(at point: NSPoint) -> Int? {
        guard layout.positions.count == scene.nodes.count else { return nil }
        return order.first { index in
            let center = place(index)
            return hypot(center.x - point.x, center.y - point.y) <= max(radius(index) + 4, 8)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        hovered = node(at: convert(event.locationInWindow, from: nil))
        (hovered == nil ? NSCursor.arrow : .pointingHand).set()
    }

    override func mouseExited(with event: NSEvent) {
        if grabbed == nil { hovered = nil }
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        window?.makeFirstResponder(nil)
        hovered = node(at: point)
        grabbed = (hovered, point, false)
        if event.clickCount == 2, hovered == nil { fit() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grabbed else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard grabbed.moved || hypot(point.x - grabbed.start.x, point.y - grabbed.start.y) > 3 else { return }
        self.grabbed?.moved = true
        fits = false
        if let index = grabbed.index {
            layout.held = (index, (SIMD2(Double(point.x), Double(point.y)) - offset) / scale)
            if calmly { layout.step(); needsDisplay = true } else { run() }
        } else {
            offset += SIMD2(Double(event.deltaX), Double(event.deltaY))
            NSCursor.closedHand.set()
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { grabbed = nil }
        layout.held = nil
        if let grabbed, !grabbed.moved, let index = grabbed.index, scene.nodes.indices.contains(index) { onOpen(scene.nodes[index]) }
        mouseMoved(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command) || !event.hasPreciseScrollingDeltas {
            // The wheel of a mouse has no sideways movement, so it zooms.
            zoom(by: exp(Double(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 0.01 : 0.08)), at: point)
        } else {
            fits = false
            offset += SIMD2(Double(event.scrollingDeltaX), Double(event.scrollingDeltaY))
            needsDisplay = true
        }
    }

    override func magnify(with event: NSEvent) { zoom(by: 1 + Double(event.magnification), at: convert(event.locationInWindow, from: nil)) }
}

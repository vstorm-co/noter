import SwiftUI

/// The graph as it is drawn: where everything is, how large, and what is lit. The canvases of both apps stand on it and add
/// the pointer or the fingers.
final class GraphDrawing {
    private static let zooms = 0.08...4.0
    private static let labelLimit = 140

    private(set) var scene = GraphScene()
    var layout = GraphLayout()
    private var neighbours: [Set<Int>] = []
    private var labels: [(text: NSAttributedString, size: CGSize)] = []
    /// The most linked first: they get their labels before others.
    private var order: [Int] = []
    private var matching: Set<Int>?
    private var query = ""
    private var current: String?
    /// Under the pointer or the finger.
    var touched: Int? { didSet { if touched != oldValue { onChange() } } }
    private(set) var scale = 1.0
    private(set) var offset = SIMD2<Double>.zero
    /// The view keeps everything in sight until the user moves it.
    private(set) var fits = true
    var bounds = CGRect.zero { didSet { if bounds != oldValue { fits ? fit() : onChange() } } }
    /// The canvas has to draw itself again.
    var onChange: () -> Void = {}
    private var loading: Task<Void, Never>?

    /// `ready` is called when new notes have found their first places.
    func show(_ scene: GraphScene, query: String, current: String?, calmly: Bool, ready: @escaping () -> Void) {
        if scene != self.scene { replace(scene, calmly: calmly, ready: ready) }
        if query != self.query || current != self.current {
            (self.query, self.current) = (query, current)
            match()
        }
    }

    func stop() { loading?.cancel() }

    private func replace(_ scene: GraphScene, calmly: Bool, ready: @escaping () -> Void) {
        self.scene = scene
        loading?.cancel()
        let old = layout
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
            self.touched = nil
            self.write()
            self.match()
            if self.fits { self.fit() }
            ready()
        }
    }

    private func write() {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        labels = scene.nodes.map { node in
            let title = node.title.count > 34 ? node.title.prefix(33) + "…" : node.title
            let color = node.kind == .missing || node.kind == .tag ? Theme.secondary : Theme.text
            let text = NSAttributedString(string: title, attributes: [.font: PlatformFont.systemFont(ofSize: 11.5, weight: node.degree > 5 ? .medium : .regular), .foregroundColor: color, .paragraphStyle: style])
            return (text, text.size())
        }
    }

    private func match() {
        let words = query.split(separator: " ")
        matching = words.isEmpty ? nil : Set(scene.nodes.indices.filter { index in words.allSatisfy { scene.nodes[index].title.localizedStandardContains($0) } })
        onChange()
    }

    /// Moves everything a little. False when there is nothing left to move.
    func step() -> Bool {
        guard isReady, !layout.isCalm else { return false }
        layout.step()
        if fits { fit() }
        onChange()
        return true
    }

    private var isReady: Bool { layout.positions.count == scene.nodes.count && labels.count == scene.nodes.count }

    // MARK: Moving the view

    func fit() {
        fits = true
        onChange()
        guard let first = layout.positions.first, bounds.width > 0 else { return }
        var (low, high) = (first, first)
        for place in layout.positions { low = pointwiseMin(low, place); high = pointwiseMax(high, place) }
        let room = pointwiseMax(SIMD2(Double(bounds.width) - 140, Double(bounds.height) - 130), SIMD2(repeating: 40))
        let size = pointwiseMax(high - low, SIMD2(repeating: 1))
        scale = min(max((room / size).min(), Self.zooms.lowerBound), 1.5)
        offset = SIMD2(Double(bounds.midX), Double(bounds.midY) + 16) - (low + high) / 2 * scale
    }

    func zoom(by factor: Double, at point: CGPoint? = nil) {
        fits = false
        let new = min(max(scale * factor, Self.zooms.lowerBound), Self.zooms.upperBound)
        let anchor = point.map { SIMD2(Double($0.x), Double($0.y)) } ?? SIMD2(Double(bounds.midX), Double(bounds.midY))
        offset = anchor - (anchor - offset) * (new / scale)
        scale = new
        onChange()
    }

    func pan(by way: CGSize) {
        fits = false
        offset += SIMD2(Double(way.width), Double(way.height))
        onChange()
    }

    func hold(_ index: Int, at point: CGPoint) {
        fits = false
        layout.held = (index, (SIMD2(Double(point.x), Double(point.y)) - offset) / scale)
    }

    /// `reach` is how close to a small circle still means it.
    func node(at point: CGPoint, reach: Double) -> Int? {
        guard isReady else { return nil }
        return order.map { index in
            let center = place(index)
            return (index: index, beyond: hypot(center.x - point.x, center.y - point.y) - radius(index))
        }.filter { $0.beyond <= max(4, reach - radius($0.index)) }.min { $0.beyond < $1.beyond }?.index
    }

    // MARK: Drawing

    private func place(_ index: Int) -> CGPoint {
        let point = layout.positions[index] * scale + offset
        return CGPoint(x: point.x, y: point.y)
    }

    /// Circles grow slower than distances, so that they do not cover the picture.
    private func radius(_ index: Int) -> Double { max(scene.nodes[index].radius * min(scale.squareRoot(), 1.5), 1.6) }

    func draw(in context: CGContext) {
        guard isReady else { return }
        let lit = touched.map { neighbours[$0].union([$0]) } ?? matching
        drawLinks(in: context, dim: lit != nil)
        let view = bounds.insetBy(dx: -30, dy: -30)
        let seen = order.filter { view.contains(place($0)) }
        for index in seen.reversed() { drawNode(index, dim: lit.map { !$0.contains(index) } ?? false, in: context) }
        drawLabels(seen, lit: lit)
    }

    private func drawLinks(in context: CGContext, dim: Bool) {
        let (all, near) = (CGMutablePath(), CGMutablePath())
        for link in scene.links {
            let path = link.from == touched || link.to == touched ? near : all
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
        let strong = index == touched || node.id == current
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
        var taken: [CGRect] = []
        let first = lit.map { lit in seen.filter { $0 == touched } + seen.filter { $0 != touched && lit.contains($0) } } ?? seen
        for index in first {
            guard taken.count < Self.labelLimit else { break }
            // From afar only the most linked notes are named.
            guard lit != nil || scene.nodes[index].id == current || scene.nodes[index].radius * scale > 4.2 else { continue }
            let (center, size) = (place(index), labels[index].size)
            let rect = CGRect(x: center.x - size.width / 2, y: center.y + radius(index) + 4, width: size.width, height: size.height)
            guard index == touched || !taken.contains(where: { $0.intersects(rect.insetBy(dx: -4, dy: -1)) }) else { continue }
            taken.append(rect)
            labels[index].text.draw(in: rect)
        }
    }
}

import NoterCore
import SwiftUI
import UIKit

/// Notes as points and links as lines, for all notes or around one.
struct GraphScreen: View {
    let model: PhoneModel
    let around: FilePlace?
    @State private var graph: Graph?
    @State private var scene = GraphScene()
    @State private var query = ""
    @AppStorage("graphTags") private var tags = false
    @AppStorage("graphMissing") private var missing = true
    @AppStorage("graphLonely") private var lonely = true
    @AppStorage("graphDepth") private var depth = 1

    private var options: GraphScene.Options { .init(tags: tags, missing: missing, lonely: lonely, around: around?.path, depth: depth) }

    var body: some View {
        GraphCanvasView(scene: scene, query: query, current: around?.path, onOpen: open)
            .ignoresSafeArea()
            .overlay {
                if graph != nil, scene.nodes.isEmpty {
                    EmptyPlace(symbol: "point.3.connected.trianglepath.dotted", title: tr("Nothing to connect yet"), detail: tr("Write [[ in a note to link it to another one."))
                }
            }
            .background { Color(\.content).ignoresSafeArea() }
            .navigationTitle(around.map { PhoneModel.title(of: $0.path) } ?? tr("Graph")).navigationBarTitleDisplayMode(.inline)
            .toolbar(around == nil ? .automatic : .hidden, for: .tabBar)
            .searchable(text: $query, prompt: tr("Find in the graph"))
            .onSubmit(of: .search) { if let first = scene.nodes.first(where: { $0.title.localizedStandardContains(query) }) { open(first) } }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu(tr("What the graph shows"), systemImage: "slider.horizontal.3") {
                        Toggle(tr("Tags"), isOn: $tags)
                        Toggle(tr("Notes not written yet"), isOn: $missing)
                        if around == nil { Toggle(tr("Notes without links"), isOn: $lonely) } else {
                            Picker(tr("Distance from the note"), selection: $depth) { ForEach(1..<4) { Text("\($0)").tag($0) } }.pickerStyle(.menu)
                        }
                    }
                }
            }
            // Notes change with every save; only their links and names matter here, and the core compares those quickly.
            .task(id: model.notes.map(\.modifiedMs)) {
                guard let found = await model.attempt({ try $0.graph() }), found != graph else { return }
                graph = found
            }
            .onChange(of: graph) { build() }
            .onChange(of: options) { build() }
    }

    private func build() { if let graph { scene = GraphScene(graph, options) } }

    private func open(_ node: GraphScene.Node) {
        switch node.kind {
        case .note, .board: model.push(node.id)
        case .tag: model.screens.append(.tag(String(node.title.dropFirst())))
        case .missing: Task { await model.create(title: node.title) }
        }
    }
}

private struct GraphCanvasView: UIViewRepresentable {
    let scene: GraphScene
    let query: String
    /// The note in the middle.
    let current: String?
    let onOpen: (GraphScene.Node) -> Void

    func makeUIView(context: Context) -> GraphCanvas { GraphCanvas() }

    func updateUIView(_ view: GraphCanvas, context: Context) {
        view.onOpen = onOpen
        view.calmly = context.environment.accessibilityReduceMotion
        view.show(scene, query: query, current: current)
    }

    static func dismantleUIView(_ view: GraphCanvas, coordinator: ()) { view.stop() }
}

/// Shows the graph and follows the fingers: one moves the view or a note, two make it larger, two taps show everything.
final class GraphCanvas: UIView, UIGestureRecognizerDelegate {
    var onOpen: (GraphScene.Node) -> Void = { _ in }
    var calmly = false
    let drawing = GraphDrawing()
    private var link: CADisplayLink?

    init() {
        super.init(frame: .zero)
        (backgroundColor, contentMode, isAccessibilityElement, accessibilityTraits) = (.clear, .redraw, true, .image)
        drawing.onChange = { [weak self] in self?.setNeedsDisplay() }
        let twice = UITapGestureRecognizer(target: self, action: #selector(tappedTwice))
        twice.numberOfTapsRequired = 2
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.require(toFail: twice)
        for gesture in [twice, tap, UIPanGestureRecognizer(target: self, action: #selector(panned)), UIPinchGestureRecognizer(target: self, action: #selector(pinched))] {
            gesture.delegate = self
            addGestureRecognizer(gesture)
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: GraphCanvas, _) in view.setNeedsDisplay() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func show(_ scene: GraphScene, query: String, current: String?) {
        drawing.show(scene, query: query, current: current, calmly: calmly) { [weak self] in if self?.calmly == false { self?.run() } }
        accessibilityLabel = tr("Graph: \(scene.nodes.count) notes, \(scene.links.count) links")
    }

    func stop() {
        drawing.stop()
        link?.invalidate()
        link = nil
    }

    private func run() {
        guard link == nil, window != nil else { return }
        link = CADisplayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func tick() {
        guard !drawing.step() else { return }
        link?.invalidate()
        link = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stop() } else if !calmly { run() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The canvas goes below the bars, but the notes start between them.
        drawing.bounds = bounds.inset(by: safeAreaInsets)
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    override func draw(_ rect: CGRect) {
        if let context = UIGraphicsGetCurrentContext() { drawing.draw(in: context) }
    }

    // MARK: Fingers

    private func node(at point: CGPoint) -> Int? { drawing.node(at: point, reach: 24) }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        if let index = node(at: gesture.location(in: self)) { onOpen(drawing.scene.nodes[index]) }
    }

    @objc private func tappedTwice() { drawing.fit() }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        let (point, way) = (gesture.location(in: self), gesture.translation(in: self))
        gesture.setTranslation(.zero, in: self)
        switch gesture.state {
        case .began: drawing.touched = gesture.numberOfTouches == 1 ? node(at: CGPoint(x: point.x - way.x, y: point.y - way.y)) : nil
        case .changed: break
        default: return release()
        }
        // A second finger means the whole picture.
        if gesture.numberOfTouches > 1 { release() }
        if let index = drawing.touched {
            drawing.hold(index, at: point)
            if calmly { _ = drawing.step() } else { run() }
        } else {
            drawing.pan(by: CGSize(width: way.x, height: way.y))
        }
    }

    private func release() { (drawing.layout.held, drawing.touched) = (nil, nil) }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        drawing.zoom(by: gesture.scale, at: gesture.location(in: self))
        gesture.scale = 1
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { gesture.view === other.view && !(gesture is UITapGestureRecognizer) }

    /// iOS 26 goes back with a swipe anywhere on the screen. Here that moves the graph; the edge still goes back.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        gesture is UIPanGestureRecognizer && other is UIPanGestureRecognizer && !(other is UIScreenEdgePanGestureRecognizer) && other.view !== self && other.view.map(isDescendant) == true
    }
}

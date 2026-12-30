import NoterCore
import SwiftUI

/// Notes as points and links as lines.
struct GraphView: View {
    let model: AppModel
    @Environment(\.windowButtons) private var windowButtons
    @State private var graph: Graph?
    @State private var scene = GraphScene()
    @State private var query = ""
    @State private var choosing = false
    @State private var control = GraphControl()
    @AppStorage("graphTags") private var tags = false
    @AppStorage("graphMissing") private var missing = true
    @AppStorage("graphLonely") private var lonely = true
    @AppStorage("graphDepth") private var depth = 1
    @FocusState private var typing: Bool

    private var options: GraphScene.Options { .init(tags: tags, missing: missing, lonely: lonely, around: model.graphAround, depth: depth) }

    var body: some View {
        ZStack(alignment: .top) {
            GraphCanvasView(scene: scene, query: query, current: model.document?.path, control: control, onOpen: open)
            if graph != nil, scene.nodes.isEmpty {
                VStack(spacing: 6) {
                    Text(tr("Nothing to connect yet")).font(.system(size: 15, weight: .medium))
                    Text(tr("Write [[ in a note to link it to another one.")).font(.system(size: 13)).foregroundStyle(Color(\.secondary))
                }
                .frame(maxHeight: .infinity)
            }
            header
        }
        .overlay(alignment: .bottomTrailing) { zoom.padding(16) }
        .overlay(alignment: .bottomLeading) {
            Text(tr("Notes: \(scene.nodes.count { $0.kind == .note || $0.kind == .board })  Links: \(scene.links.count)"))
                .font(.system(size: 12)).monospacedDigit().foregroundStyle(Color(\.secondary)).padding(.leading, 24).padding(.bottom, 24)
        }
        .background(PaneBackground(color: \.content, from: .window))
        // Notes change with every save; only their links and names matter here, and the core compares those quickly.
        .task(id: model.notes.map(\.modifiedMs)) {
            guard let found = await model.attempt({ try $0.graph() }), found != graph else { return }
            graph = found
        }
        .onChange(of: graph) { build() }
        .onChange(of: options) { build() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let around = model.graphAround {
                VStack(alignment: .leading, spacing: 1) {
                    Text(AppModel.title(of: around)).font(.system(size: 22, weight: .bold)).tracking(-0.4).lineLimit(1)
                    Button(tr("Show all notes")) { model.graphAround = nil }.buttonStyle(.plain).font(.system(size: 12.5)).foregroundStyle(Color(\.accent))
                }
            } else {
                Text(SidebarPart.graph.name).font(.system(size: 22, weight: .bold)).tracking(-0.4)
            }
            Spacer(minLength: 12)
            HStack(spacing: 0) {
                Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(Color(\.secondary)).padding(.leading, 13)
                TextField(tr("Find in the graph"), text: $query).textFieldStyle(.plain).font(.system(size: 13.5)).focused($typing)
                    .frame(width: 150, height: 34).padding(.leading, 7)
                    .onSubmit { if let first = scene.nodes.first(where: { $0.title.localizedStandardContains(query) }), !query.isEmpty { open(first) } }
                    .onExitCommand { query = ""; typing = false }
                IconButton(symbol: "slider.horizontal.3", label: tr("What the graph shows"), active: choosing) { choosing.toggle() }
                    .popover(isPresented: $choosing, arrowEdge: .bottom) { choices }
            }
            .padding(3).floating()
        }
        .padding(.leading, max(24, windowButtons + 8)).padding(.trailing, 16).padding(.top, 12)
    }

    private var zoom: some View {
        VStack(spacing: 0) {
            IconButton(symbol: "plus", label: tr("Zoom in")) { control.zoom(by: 1.35) }
            IconButton(symbol: "minus", label: tr("Zoom out")) { control.zoom(by: 1 / 1.35) }
            IconButton(symbol: "arrow.up.left.and.down.right.and.arrow.up.right.and.down.left", label: tr("Show everything")) { control.fit() }
        }
        .padding(3).floating(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 4) {
            choice(tr("Tags"), $tags)
            choice(tr("Notes not written yet"), $missing)
            if model.graphAround == nil {
                choice(tr("Notes without links"), $lonely)
            } else {
                Text(tr("Distance from the note")).font(.system(size: 12, weight: .medium)).foregroundStyle(Color(\.secondary)).padding(.top, 8)
                Choice(label: tr("Distance from the note"), value: $depth, options: [(1, "1"), (2, "2"), (3, "3")], wide: true)
            }
        }
        .padding(14).frame(width: 250)
    }

    private func choice(_ title: String, _ value: Binding<Bool>) -> some View {
        HStack {
            Text(title).font(.system(size: 13.5))
            Spacer()
            Toggle(title, isOn: value).toggleStyle(.switch).controlSize(.mini).labelsHidden()
        }
        .frame(height: 28)
    }

    private func build() { if let graph { scene = GraphScene(graph, options) } }

    private func open(_ node: GraphScene.Node) {
        switch node.kind {
        case .note: Task { await model.show(node.id) }
        case .board: model.place = .board(node.id)
        case .tag: model.place = .tag(String(node.title.dropFirst()))
        case .missing: Task { await model.create(title: node.title) }
        }
    }
}

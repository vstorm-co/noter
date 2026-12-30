import Foundation
import NoterCore
import Testing
@testable import Noter

struct GraphTests {
    private let graph = Graph(
        nodes: [
            GraphNode(path: "a.md", title: "a", kind: .note, tags: ["Dom"]), GraphNode(path: "b.md", title: "b", kind: .note, tags: ["dom"]),
            GraphNode(path: "c.md", title: "c", kind: .board, tags: []), GraphNode(path: "sam.md", title: "sam", kind: .note, tags: []),
            GraphNode(path: "", title: "Nowa", kind: .missing, tags: []),
        ],
        links: [GraphLink(from: 0, to: 1), GraphLink(from: 1, to: 2), GraphLink(from: 0, to: 4)]
    )

    @Test func optionsChooseWhatIsShown() {
        #expect(GraphScene(graph, .init()).nodes.map(\.title) == ["a", "b", "c", "sam", "Nowa"])
        let bare = GraphScene(graph, .init(missing: false, lonely: false))
        #expect(bare.nodes.map(\.title) == ["a", "b", "c"])
        #expect(bare.nodes.map(\.degree) == [1, 2, 1])
        #expect(bare.links.map(\.to) == [1, 2])
        let tags = GraphScene(graph, .init(tags: true))
        #expect(tags.nodes.last?.title == "#Dom")
        #expect(tags.nodes.last?.degree == 2)
    }

    @Test func neighboursAreCountedInSteps() {
        #expect(GraphScene(graph, .init(around: "a.md")).nodes.map(\.title) == ["a", "b", "Nowa"])
        #expect(GraphScene(graph, .init(around: "a.md", depth: 2)).nodes.map(\.title) == ["a", "b", "c", "Nowa"])
        #expect(GraphScene(graph, .init(around: "sam.md")).nodes.map(\.title) == ["sam"])
    }

    @Test func groupsStandApartAndNotesDoNotCoverEachOther() {
        // Two stars of six notes, with no link between them.
        let nodes = (0..<12).map { GraphNode(path: "\($0).md", title: "\($0)", kind: .note, tags: []) }
        let links = (1..<6).flatMap { [GraphLink(from: 0, to: UInt32($0)), GraphLink(from: 6, to: UInt32($0 + 6))] }
        let scene = GraphScene(Graph(nodes: nodes, links: links), .init())
        var layout = GraphLayout()
        layout.show(scene)
        for _ in 0..<400 { layout.step() }
        #expect(layout.isCalm)
        func distance(_ a: Int, _ b: Int) -> Double { let way = layout.positions[a] - layout.positions[b]; return (way * way).sum().squareRoot() }
        let linked = scene.links.map { distance($0.from, $0.to) }.max() ?? 0
        #expect(distance(0, 6) > linked)
        for a in 0..<12 { for b in 0..<a { #expect(distance(a, b) > scene.nodes[a].radius + scene.nodes[b].radius) } }
    }

    @Test func notesThatStayKeepTheirPlaces() {
        var layout = GraphLayout()
        layout.show(GraphScene(graph, .init()))
        for _ in 0..<50 { layout.step() }
        let before = layout.positions
        layout.show(GraphScene(graph, .init(missing: false)))
        #expect(layout.positions == Array(before.prefix(4)))
    }

    @Test func aLargeVaultMovesSmoothly() {
        let nodes = (0..<3000).map { GraphNode(path: "\($0).md", title: "\($0)", kind: .note, tags: []) }
        let links = (1..<3000).map { GraphLink(from: UInt32($0), to: UInt32($0 / 5)) }
        var layout = GraphLayout()
        layout.show(GraphScene(Graph(nodes: nodes, links: links), .init()))
        for _ in 0..<60 { layout.step() }
        let time = ContinuousClock().measure { for _ in 0..<20 { layout.step() } } / 20
        print("noter-timing graph step \(time)")
        #expect(time < .milliseconds(30))
    }
}

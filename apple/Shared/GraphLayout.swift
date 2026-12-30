import Foundation
import NoterCore

/// What is drawn in the graph: notes, and tags when they are wanted.
nonisolated struct GraphScene: Equatable, Sendable {
    enum Kind: Sendable { case note, board, missing, tag }
    struct Node: Identifiable, Equatable, Sendable {
        /// The path, or a name that no path can have.
        let id: String
        let title: String
        let kind: Kind
        var degree = 0
        /// Room taken on the canvas at full size.
        var radius: Double { min(4.5 + 1.7 * Double(degree).squareRoot(), 20) }
    }
    struct Options: Equatable, Sendable {
        var tags = false
        var missing = true
        var lonely = true
        /// Only what is this many links away from a note.
        var around: String?
        var depth = 1
    }

    var nodes: [Node] = []
    var links: [(from: Int, to: Int)] = []

    static func == (a: Self, b: Self) -> Bool { a.nodes == b.nodes && a.links.elementsEqual(b.links, by: ==) }

    init() {}

    init(_ graph: Graph, _ options: Options) {
        var nodes = graph.nodes.map { node in
            let kind: Kind = switch node.kind { case .note: .note; case .board: .board; case .missing: .missing }
            return Node(id: node.path.isEmpty ? "?" + node.title : node.path, title: node.title, kind: kind)
        }
        var links = graph.links.map { (from: Int($0.from), to: Int($0.to)) }
        if options.tags {
            var places: [String: Int] = [:]
            for (index, node) in graph.nodes.enumerated() {
                for tag in node.tags {
                    let key = tag.lowercased()
                    if places[key] == nil {
                        places[key] = nodes.count
                        nodes.append(Node(id: "#" + key, title: "#" + tag, kind: .tag))
                    }
                    if let place = places[key] { links.append((index, place)) }
                }
            }
        }
        var kept = nodes.map { options.missing || $0.kind != .missing }
        if let around = options.around {
            let start = nodes.firstIndex { $0.id == around }
            var near = Set(start.map { [$0] } ?? [])
            for _ in 0..<options.depth {
                let reached = near
                for link in links where kept[link.from] && kept[link.to] {
                    if reached.contains(link.from) { near.insert(link.to) }
                    if reached.contains(link.to) { near.insert(link.from) }
                }
            }
            for index in kept.indices where !near.contains(index) { kept[index] = false }
        }
        links = links.filter { kept[$0.from] && kept[$0.to] }
        for link in links { nodes[link.from].degree += 1; nodes[link.to].degree += 1 }
        if !options.lonely, options.around == nil { for index in kept.indices where nodes[index].degree == 0 { kept[index] = false } }
        var places = [Int](repeating: 0, count: nodes.count)
        for index in nodes.indices where kept[index] { places[index] = self.nodes.count; self.nodes.append(nodes[index]) }
        self.links = links.map { (places[$0.from], places[$0.to]) }
    }
}

/// Finds places for the nodes: links pull, nodes push each other away, and everything stays around the middle.
nonisolated struct GraphLayout: Sendable {
    private static let reach = 340.0
    private static let push = 900.0
    private static let length = 62.0
    private static let calm = 0.004

    private(set) var positions: [SIMD2<Double>] = []
    private var speeds: [SIMD2<Double>] = []
    private var ids: [String] = []
    private var links: [(from: Int, to: Int)] = []
    private var degrees: [Double] = []
    private var radii: [Double] = []
    /// How much is still moving, from 1 down to 0.
    private(set) var heat = 0.0
    /// Held by the pointer.
    var held: (index: Int, place: SIMD2<Double>)?

    var isCalm: Bool { heat < Self.calm && held == nil }

    /// Nodes that were there keep their places, and new ones start next to what they are linked to.
    mutating func show(_ scene: GraphScene) {
        let old = Dictionary(zip(ids, positions), uniquingKeysWith: { first, _ in first })
        ids = scene.nodes.map(\.id)
        links = scene.links
        degrees = scene.nodes.map { Double(max($0.degree, 1)) }
        radii = scene.nodes.map(\.radius)
        var neighbours = [[Int]](repeating: [], count: ids.count)
        for link in links { neighbours[link.from].append(link.to); neighbours[link.to].append(link.from) }
        let start = Self.start(neighbours)
        positions = ids.indices.map { index in
            if let known = old[ids[index]] { return known }
            if let near = neighbours[index].compactMap({ old[ids[$0]] }).first { return near + SIMD2(cos(Double(index)), sin(Double(index))) * 40 }
            return start[index]
        }
        speeds = Array(repeating: .zero, count: ids.count)
        held = nil
        heat = old.isEmpty ? 1 : 0.35
    }

    /// Each group is opened like a fan around its most linked note, so that links hardly cross before anything moves.
    private static func start(_ neighbours: [[Int]]) -> [SIMD2<Double>] {
        var positions = [SIMD2<Double>](repeating: .zero, count: neighbours.count)
        var parents = [Int?](repeating: nil, count: neighbours.count)
        var seen = [Bool](repeating: false, count: neighbours.count)
        var groups: [[Int]] = []
        for root in neighbours.indices.sorted(by: { (neighbours[$0].count, $1) > (neighbours[$1].count, $0) }) where !seen[root] {
            seen[root] = true
            var (group, next) = ([root], 0)
            while next < group.count {
                for other in neighbours[group[next]] where !seen[other] {
                    (seen[other], parents[other]) = (true, group[next])
                    group.append(other)
                }
                next += 1
            }
            groups.append(group)
        }
        var (angle, distance) = (0.0, 0.0)
        for group in groups.sorted(by: { $0.count > $1.count }) {
            let reach = 34 * Double(group.count).squareRoot()
            let center = SIMD2(cos(angle), sin(angle)) * (distance == 0 ? 0 : distance + reach)
            if distance == 0 { distance = reach } else { distance += 60 / max(distance, 60) * reach; angle += 2.399963 }
            var sizes: [Int: Double] = [:]
            for node in group.reversed() {
                sizes[node, default: 0] += 1
                if let parent = parents[node] { sizes[parent, default: 0] += sizes[node] ?? 1 }
            }
            // Where the fan of a node begins, how wide it is, and how far from the middle.
            var fans = [group[0]: (from: 0.0, width: 2 * Double.pi, depth: 0.0)]
            positions[group[0]] = center
            for node in group.dropFirst() {
                guard let parent = parents[node], let fan = fans[parent] else { continue }
                let width = fan.width * (sizes[node] ?? 1) / max((sizes[parent] ?? 2) - 1, 1)
                fans[parent]?.from += width
                fans[node] = (fan.from, width, fan.depth + 1)
                let middle = fan.from + width / 2
                positions[node] = center + SIMD2(cos(middle), sin(middle)) * ((fan.depth + 1) * 80)
            }
        }
        return positions
    }

    /// Runs until little moves or the time is over.
    mutating func settle(for time: Duration = .milliseconds(900), to target: Double = 0.06) {
        let end = ContinuousClock.now + time
        while heat > target, ContinuousClock.now < end { step() }
    }

    mutating func step() {
        guard !positions.isEmpty else { heat = 0; return }
        heat += ((held == nil ? 0 : 0.25) - heat) * 0.024
        for link in links {
            var way = positions[link.to] + speeds[link.to] - positions[link.from] - speeds[link.from]
            let distance = max((way * way).sum().squareRoot(), 0.01)
            let (a, b) = (degrees[link.from], degrees[link.to])
            way *= (distance - Self.length - radii[link.from] - radii[link.to]) / distance * heat / min(a, b)
            // The end with fewer links moves more.
            speeds[link.to] -= way * (a / (a + b))
            speeds[link.from] += way * (b / (a + b))
        }
        repel()
        for index in positions.indices {
            speeds[index] -= positions[index] * 0.045 * heat
            speeds[index] *= 0.6
            positions[index] += speeds[index]
        }
        if let held, positions.indices.contains(held.index) { (positions[held.index], speeds[held.index]) = (held.place, .zero) }
    }

    /// Only near nodes push each other, so a large vault does not compare every pair.
    private mutating func repel() {
        var low = positions[0], high = positions[0]
        for place in positions { low = pointwiseMin(low, place); high = pointwiseMax(high, place) }
        let size = max(Self.reach, (high - low).max() / 128)
        let columns = Int((high.x - low.x) / size) + 1
        let rows = Int((high.y - low.y) / size) + 1
        // The nodes of a cell are a chain: the last one, and before each one the one before it.
        var last = [Int32](repeating: -1, count: columns * rows)
        var before = [Int32](repeating: -1, count: positions.count)
        let (heat, reach) = (heat, Self.reach * Self.reach)
        positions.withUnsafeBufferPointer { positions in
            speeds.withUnsafeMutableBufferPointer { speeds in
                for index in positions.indices {
                    let (column, row) = (Int((positions[index].x - low.x) / size), Int((positions[index].y - low.y) / size))
                    for y in max(row - 1, 0)...min(row + 1, rows - 1) {
                        for x in max(column - 1, 0)...min(column + 1, columns - 1) {
                            var other = last[y * columns + x]
                            while other >= 0 {
                                var way = positions[index] - positions[Int(other)]
                                if way == .zero { way = SIMD2(0.1, 0.1 * Double(index % 7 + 1)) }
                                let square = (way * way).sum()
                                if square < reach {
                                    let force = way * (Self.push * heat / max(square, 60) * (1 - square / reach) / 12)
                                    speeds[index] += force
                                    speeds[Int(other)] -= force
                                }
                                other = before[Int(other)]
                            }
                        }
                    }
                    before[index] = last[row * columns + column]
                    last[row * columns + column] = Int32(index)
                }
            }
        }
    }
}

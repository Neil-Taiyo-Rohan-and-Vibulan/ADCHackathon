import Foundation

/// Binary min-heap keyed by Double priority; ties broken by insertion order (deterministic).
public struct MinHeap<Element> {
    private var storage: [(priority: Double, seq: Int, element: Element)] = []
    private var counter = 0

    public init() {}
    public var isEmpty: Bool { storage.isEmpty }
    public var count: Int { storage.count }

    public mutating func push(_ element: Element, priority: Double) {
        storage.append((priority, counter, element)); counter += 1
        siftUp(storage.count - 1)
    }

    public mutating func pop() -> (element: Element, priority: Double)? {
        guard !storage.isEmpty else { return nil }
        storage.swapAt(0, storage.count - 1)
        let top = storage.removeLast()
        if !storage.isEmpty { siftDown(0) }
        return (top.element, top.priority)
    }

    private func less(_ i: Int, _ j: Int) -> Bool {
        let a = storage[i], b = storage[j]
        return a.priority < b.priority || (a.priority == b.priority && a.seq < b.seq)
    }

    private mutating func siftUp(_ i: Int) {
        var c = i
        while c > 0 {
            let p = (c - 1) / 2
            guard less(c, p) else { return }
            storage.swapAt(c, p); c = p
        }
    }

    private mutating func siftDown(_ i: Int) {
        var p = i
        while true {
            let l = 2 * p + 1, r = l + 1
            var m = p
            if l < storage.count && less(l, m) { m = l }
            if r < storage.count && less(r, m) { m = r }
            if m == p { return }
            storage.swapAt(p, m); p = m
        }
    }
}

public struct RoutingPolicy: Hashable, Sendable {
    /// When true, only edges with accessibility_status == verified_accessible are used.
    public var requireVerifiedAccessible: Bool
    /// MVP: same-floor only. Cross-floor edges are ignored unless explicitly enabled later.
    public var allowCrossFloor: Bool

    public init(requireVerifiedAccessible: Bool = false, allowCrossFloor: Bool = false) {
        self.requireVerifiedAccessible = requireVerifiedAccessible; self.allowCrossFloor = allowCrossFloor
    }
}

public enum RoutingError: Error, Equatable {
    case unknownNode(EntityID)
    case unknownEdge(EntityID)
    case invalidEdgeFraction(Double)
    case unreachable
}

public enum RouteStart: Hashable, Sendable {
    case node(EntityID)
    /// Temporary start on an edge; `fraction` is 0 at fromNode, 1 at toNode.
    case onEdge(edgeId: EntityID, fraction: Double)

    public static let virtualNodeID = "__start__"
}

public struct NavigationGraph: Sendable {
    public struct Arc: Hashable, Sendable { public let to: EntityID; public let edgeId: EntityID; public let weight: Double }

    public let nodes: [EntityID: NavigationNode]
    public let edges: [EntityID: NavigationEdge]
    public let policy: RoutingPolicy
    private let adjacency: [EntityID: [Arc]]

    public init(nodes: [NavigationNode], edges: [NavigationEdge], policy: RoutingPolicy = .init()) {
        let nodeMap = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var adj: [EntityID: [Arc]] = [:]
        var usable: [EntityID: NavigationEdge] = [:]
        for e in edges {
            guard let a = nodeMap[e.fromNodeId], let b = nodeMap[e.toNodeId] else { continue }
            guard NavigationGraph.isUsable(e, from: a, to: b, policy: policy) else { continue }
            usable[e.id] = e
            adj[e.fromNodeId, default: []].append(Arc(to: e.toNodeId, edgeId: e.id, weight: e.weightMeters))
            if e.bidirectional {
                adj[e.toNodeId, default: []].append(Arc(to: e.fromNodeId, edgeId: e.id, weight: e.weightMeters))
            }
        }
        // Deterministic neighbour order so equal-cost ties resolve identically on every run.
        for k in adj.keys { adj[k]!.sort { ($0.to, $0.edgeId) < ($1.to, $1.edgeId) } }
        self.nodes = nodeMap; self.edges = usable; self.policy = policy; self.adjacency = adj
    }

    public init(dataset: BuildingDataset, floorId: EntityID, policy: RoutingPolicy = .init()) {
        let ns = dataset.nodes.filter { $0.floorId == floorId }
        self.init(nodes: ns, edges: dataset.edges, policy: policy)
    }

    static func isUsable(_ e: NavigationEdge, from a: NavigationNode, to b: NavigationNode, policy: RoutingPolicy) -> Bool {
        guard e.isActive, e.weightMeters.isFinite, e.weightMeters > 0 else { return false }
        if policy.requireVerifiedAccessible && e.accessibilityStatus != .verifiedAccessible { return false }
        if a.floorId != b.floorId && !policy.allowCrossFloor { return false }
        return true
    }

    public func neighbors(of id: EntityID) -> [Arc] { adjacency[id] ?? [] }

    public func position(of id: EntityID) -> Vec2? { nodes[id]?.position }

    /// Dijkstra shortest path.
    public func shortestRoute(from start: RouteStart, to destination: EntityID) throws -> NavigationRoute {
        guard nodes[destination] != nil else { throw RoutingError.unknownNode(destination) }

        var seeds: [(node: EntityID, cost: Double, edge: EntityID?)] = []
        var startPos: Vec2
        var startID: EntityID
        switch start {
        case .node(let id):
            guard let n = nodes[id] else { throw RoutingError.unknownNode(id) }
            startPos = n.position; startID = id
            seeds = [(id, 0, nil)]
        case .onEdge(let edgeId, let f):
            guard let e = edges[edgeId] else { throw RoutingError.unknownEdge(edgeId) }
            guard f.isFinite, f >= 0, f <= 1 else { throw RoutingError.invalidEdgeFraction(f) }
            let a = nodes[e.fromNodeId]!.position, b = nodes[e.toNodeId]!.position
            startPos = a + (b - a) * f; startID = RouteStart.virtualNodeID
            // Direction-respecting: a directed edge can only be continued toward toNode.
            seeds.append((e.toNodeId, (1 - f) * e.weightMeters, edgeId))
            if e.bidirectional { seeds.append((e.fromNodeId, f * e.weightMeters, edgeId)) }
        }

        var dist: [EntityID: Double] = [:]
        var prev: [EntityID: (node: EntityID, edge: EntityID)] = [:]
        var heap = MinHeap<EntityID>()
        for s in seeds where s.cost < (dist[s.node] ?? .infinity) {
            dist[s.node] = s.cost
            if let edge = s.edge { prev[s.node] = (startID, edge) }
            heap.push(s.node, priority: s.cost)
        }
        var settled = Set<EntityID>()
        while let (u, d) = heap.pop() {
            if settled.contains(u) { continue }
            settled.insert(u)
            if u == destination { break }
            for arc in neighbors(of: u) where !settled.contains(arc.to) {
                let nd = d + arc.weight
                if nd < (dist[arc.to] ?? .infinity) {
                    dist[arc.to] = nd; prev[arc.to] = (u, arc.edgeId)
                    heap.push(arc.to, priority: nd)
                }
            }
        }
        guard let total = dist[destination], settled.contains(destination) else { throw RoutingError.unreachable }

        var nodeIds = [destination], edgeIds: [EntityID] = []
        var cur = destination
        while cur != startID, let p = prev[cur] {
            edgeIds.append(p.edge); nodeIds.append(p.node); cur = p.node
        }
        if case .node = start, nodeIds.last != startID { throw RoutingError.unreachable }
        nodeIds.reverse(); edgeIds.reverse()
        let positions = nodeIds.map { $0 == RouteStart.virtualNodeID ? startPos : nodes[$0]!.position }
        let maneuvers = ManeuverBuilder.build(nodeIds: nodeIds, positions: positions)
        return NavigationRoute(nodeIds: nodeIds, edgeIds: edgeIds, positions: positions,
                               distanceMeters: total, maneuvers: maneuvers)
    }
}

public enum ManeuverBuilder {
    /// Turn classification by signed angle (CCW positive = left), degrees.
    public static func classify(turnRadians: Double) -> ManeuverKind {
        let deg = normalizeAngle(turnRadians) * 180 / .pi
        let m = abs(deg)
        if m < 25 { return .straight }
        if m > 150 { return .uTurn }
        if m < 60 { return deg > 0 ? .slightLeft : .slightRight }
        return deg > 0 ? .left : .right
    }

    public static func build(nodeIds: [EntityID], positions: [Vec2]) -> [Maneuver] {
        guard let first = nodeIds.first else { return [] }
        var out = [Maneuver(kind: .depart, nodeId: first, distanceFromStartMeters: 0)]
        var travelled = 0.0
        if positions.count >= 2 {
            for i in 1..<positions.count {
                travelled += positions[i].distance(to: positions[i - 1])
                guard i < positions.count - 1 else { break }
                let inV = positions[i] - positions[i - 1], outV = positions[i + 1] - positions[i]
                guard inV.length > 1e-6, outV.length > 1e-6 else { continue }
                let kind = classify(turnRadians: atan2(inV.cross(outV), inV.dot(outV)))
                if kind != .straight {
                    out.append(Maneuver(kind: kind, nodeId: nodeIds[i], distanceFromStartMeters: travelled))
                }
            }
        }
        out.append(Maneuver(kind: .arrive, nodeId: nodeIds.last!, distanceFromStartMeters: travelled))
        return out
    }
}

/// Progress of a position along a route polyline. Pure geometry; callers decide whether the pose
/// is trustworthy enough to act on (never reroute on degraded tracking).
public struct RouteProgress: Hashable, Sendable {
    public var alongRouteMeters: Double
    public var crossTrackMeters: Double
    public var remainingMeters: Double
    public var segmentIndex: Int
    public var nextManeuver: Maneuver?
    public var distanceToNextManeuverMeters: Double?

    /// Projects `position` onto the route. `minSegment` lets callers prevent jumping backwards
    /// to an earlier segment (simple monotonic map matching).
    public static func compute(route: NavigationRoute, position: Vec2, minSegment: Int = 0) -> RouteProgress? {
        let pts = route.positions
        guard pts.count >= 2 else {
            guard let p = pts.first else { return nil }
            return RouteProgress(alongRouteMeters: 0, crossTrackMeters: position.distance(to: p), remainingMeters: 0,
                                 segmentIndex: 0, nextManeuver: route.maneuvers.last, distanceToNextManeuverMeters: 0)
        }
        var cumulative = [0.0]
        for i in 1..<pts.count { cumulative.append(cumulative[i - 1] + pts[i].distance(to: pts[i - 1])) }
        let total = cumulative.last!
        var best: (d: Double, along: Double, seg: Int)?
        for i in max(0, min(minSegment, pts.count - 2))..<(pts.count - 1) {
            let a = pts[i], b = pts[i + 1], ab = b - a
            let len2 = ab.dot(ab)
            let t = len2 > 0 ? min(1, max(0, (position - a).dot(ab) / len2)) : 0
            let proj = a + ab * t
            let d = position.distance(to: proj)
            if best == nil || d < best!.d - 1e-9 { best = (d, cumulative[i] + t * ab.length, i) }
        }
        guard let b = best else { return nil }
        let next = route.maneuvers.first { $0.kind != .depart && $0.distanceFromStartMeters > b.along + 1e-6 }
            ?? route.maneuvers.last
        return RouteProgress(alongRouteMeters: b.along, crossTrackMeters: b.d, remainingMeters: max(0, total - b.along),
                             segmentIndex: b.seg, nextManeuver: next,
                             distanceToNextManeuverMeters: next.map { max(0, $0.distanceFromStartMeters - b.along) })
    }
}

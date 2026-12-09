import Foundation

/// One single-floor piece of a (possibly multi-floor) route.
public struct RouteLeg: Hashable, Sendable {
    public var floorId: EntityID
    public var route: NavigationRoute
    /// True when this leg ends at a cross-floor connector (the user then takes stairs/elevator).
    public var exitsViaStairs: Bool
    public var nextFloorId: EntityID?
}

public enum RouteLegs {
    /// Splits where consecutive route nodes lie on different floors. A start virtual node belongs to the
    /// floor of the first real node.
    public static func split(_ route: NavigationRoute, graph: NavigationGraph) -> [RouteLeg] {
        let n = route.nodeIds.count
        guard n > 0 else { return [] }
        func floor(_ i: Int) -> EntityID? {
            if let f = graph.nodes[route.nodeIds[i]]?.floorId { return f }
            // Virtual start: use the next real node.
            return ((i + 1)..<max(n, i + 1)).lazy.compactMap { graph.nodes[route.nodeIds[$0]]?.floorId }.first
        }
        var floors: [EntityID] = []
        for i in 0..<n { floors.append(floor(i) ?? floors.last ?? "") }

        // Ranges [start, end] of node indices; consecutive legs do not share nodes (cross-floor edge between them).
        var ranges: [(Int, Int)] = []
        var s = 0
        for i in 1..<max(n, 1) where floors[i] != floors[i - 1] {
            ranges.append((s, i - 1)); s = i
        }
        ranges.append((s, n - 1))

        var legs: [RouteLeg] = []
        for (k, r) in ranges.enumerated() {
            let ids = Array(route.nodeIds[r.0...r.1])
            let pos = Array(route.positions[r.0...r.1])
            // edgeIds[i] joins nodeIds[i] and nodeIds[i+1].
            let edges = r.1 > r.0 ? Array(route.edgeIds[r.0..<min(r.1, route.edgeIds.count)]) : []
            var dist = 0.0
            for i in stride(from: 1, to: pos.count, by: 1) { dist += pos[i].distance(to: pos[i - 1]) }
            let nextFloor = k + 1 < ranges.count ? floors[ranges[k + 1].0] : nil
            let leg = NavigationRoute(nodeIds: ids, edgeIds: edges, positions: pos, distanceMeters: dist,
                                      maneuvers: ManeuverBuilder.build(nodeIds: ids, positions: pos))
            legs.append(RouteLeg(floorId: floors[r.0], route: leg, exitsViaStairs: nextFloor != nil, nextFloorId: nextFloor))
        }
        return legs
    }
}

public extension NavigationGraph {
    /// Every node and edge of the dataset (cross-floor connectors included by default).
    init(dataset: BuildingDataset, allFloors policy: RoutingPolicy = RoutingPolicy(allowCrossFloor: true)) {
        self.init(nodes: dataset.nodes, edges: dataset.edges, policy: policy)
    }
}

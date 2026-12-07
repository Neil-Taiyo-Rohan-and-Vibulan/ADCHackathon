import XCTest
@testable import TerpFinderCore

final class RoutingTests: XCTestCase {
    func node(_ id: String, _ x: Double, _ y: Double, floor: String = "f1") -> NavigationNode {
        NavigationNode(id: id, floorId: floor, xMeters: x, yMeters: y, nodeType: .hallway)
    }

    func testHeapOrdersAndBreaksTiesByInsertion() {
        var h = MinHeap<String>()
        for (e, p) in [("c", 3.0), ("a", 1.0), ("b1", 2.0), ("b2", 2.0), ("z", 0.5)] { h.push(e, priority: p) }
        var out: [String] = []
        while let x = h.pop() { out.append(x.element) }
        XCTAssertEqual(out, ["z", "a", "b1", "b2", "c"])
    }

    func testPicksLowerWeightNotFewerHops() throws {
        let ns = [node("A", 0, 0), node("B", 10, 0), node("C", 5, 1)]
        let es = [NavigationEdge(id: "AB", fromNodeId: "A", toNodeId: "B", weightMeters: 30),
                  NavigationEdge(id: "AC", fromNodeId: "A", toNodeId: "C", weightMeters: 6),
                  NavigationEdge(id: "CB", fromNodeId: "C", toNodeId: "B", weightMeters: 6)]
        let r = try NavigationGraph(nodes: ns, edges: es).shortestRoute(from: .node("A"), to: "B")
        XCTAssertEqual(r.nodeIds, ["A", "C", "B"]); XCTAssertEqual(r.edgeIds, ["AC", "CB"])
        XCTAssertEqual(r.distanceMeters, 12, accuracy: 1e-9)
    }

    func testDirectedAndDisabledEdges() throws {
        let ns = [node("A", 0, 0), node("B", 10, 0), node("C", 10, 10)]
        let es = [NavigationEdge(id: "AB", fromNodeId: "A", toNodeId: "B", weightMeters: 10, bidirectional: false),
                  NavigationEdge(id: "BC", fromNodeId: "B", toNodeId: "C", weightMeters: 10, isActive: false)]
        let g = NavigationGraph(nodes: ns, edges: es)
        XCTAssertNoThrow(try g.shortestRoute(from: .node("A"), to: "B"))
        XCTAssertThrowsError(try g.shortestRoute(from: .node("B"), to: "A")) { XCTAssertEqual($0 as? RoutingError, .unreachable) }
        XCTAssertThrowsError(try g.shortestRoute(from: .node("A"), to: "C")) { XCTAssertEqual($0 as? RoutingError, .unreachable) }
    }

    func testInvalidWeightsIgnoredAndUnknownNodes() {
        let ns = [node("A", 0, 0), node("B", 1, 0)]
        for w in [0, -1, Double.nan, .infinity] {
            let g = NavigationGraph(nodes: ns, edges: [NavigationEdge(id: "e", fromNodeId: "A", toNodeId: "B", weightMeters: w)])
            XCTAssertThrowsError(try g.shortestRoute(from: .node("A"), to: "B"))
        }
        let g = NavigationGraph(nodes: ns, edges: [])
        XCTAssertThrowsError(try g.shortestRoute(from: .node("X"), to: "B")) { XCTAssertEqual($0 as? RoutingError, .unknownNode("X")) }
    }

    func testStartEqualsDestination() throws {
        let r = try NavigationGraph(nodes: [node("A", 0, 0)], edges: []).shortestRoute(from: .node("A"), to: "A")
        XCTAssertEqual(r.nodeIds, ["A"]); XCTAssertEqual(r.distanceMeters, 0)
        XCTAssertEqual(r.maneuvers.map(\.kind), [.depart, .arrive])
    }

    func testTiesAreDeterministic() throws {
        // Two equal 20 m paths A-B-D and A-C-D.
        let ns = [node("A", 0, 0), node("B", 10, 5), node("C", 10, -5), node("D", 20, 0)]
        let es = [NavigationEdge(id: "AB", fromNodeId: "A", toNodeId: "B", weightMeters: 12),
                  NavigationEdge(id: "BD", fromNodeId: "B", toNodeId: "D", weightMeters: 12),
                  NavigationEdge(id: "AC", fromNodeId: "A", toNodeId: "C", weightMeters: 12),
                  NavigationEdge(id: "CD", fromNodeId: "C", toNodeId: "D", weightMeters: 12)]
        let first = try NavigationGraph(nodes: ns, edges: es).shortestRoute(from: .node("A"), to: "D").nodeIds
        for _ in 0..<20 {
            XCTAssertEqual(try NavigationGraph(nodes: ns.shuffled(), edges: es.shuffled()).shortestRoute(from: .node("A"), to: "D").nodeIds, first)
        }
    }

    func testMidEdgeStartRespectsDirection() throws {
        let ns = [node("A", 0, 0), node("B", 10, 0), node("C", -5, 0)]
        let bi = [NavigationEdge(id: "AB", fromNodeId: "A", toNodeId: "B", weightMeters: 10),
                  NavigationEdge(id: "CA", fromNodeId: "C", toNodeId: "A", weightMeters: 5)]
        let r = try NavigationGraph(nodes: ns, edges: bi).shortestRoute(from: .onEdge(edgeId: "AB", fraction: 0.3), to: "C")
        XCTAssertEqual(r.nodeIds, [RouteStart.virtualNodeID, "A", "C"])
        XCTAssertEqual(r.distanceMeters, 8, accuracy: 1e-9)
        XCTAssertEqual(r.positions.first!.x, 3, accuracy: 1e-9)

        var directed = bi; directed[0].bidirectional = false
        // Directed A->B: from mid-edge you cannot walk back to A.
        XCTAssertThrowsError(try NavigationGraph(nodes: ns, edges: directed).shortestRoute(from: .onEdge(edgeId: "AB", fraction: 0.3), to: "C"))
        XCTAssertThrowsError(try NavigationGraph(nodes: ns, edges: bi).shortestRoute(from: .onEdge(edgeId: "AB", fraction: 1.5), to: "C"))
    }

    func testAccessibilityPolicyAndCrossFloor() {
        let ns = [node("A", 0, 0), node("B", 10, 0), node("U", 0, 0, floor: "f2")]
        let es = [NavigationEdge(id: "AB", fromNodeId: "A", toNodeId: "B", weightMeters: 10, accessibilityStatus: .unknown),
                  NavigationEdge(id: "AU", fromNodeId: "A", toNodeId: "U", weightMeters: 5, edgeType: .elevator, accessibilityStatus: .verifiedAccessible)]
        XCTAssertThrowsError(try NavigationGraph(nodes: ns, edges: es, policy: .init(requireVerifiedAccessible: true)).shortestRoute(from: .node("A"), to: "B"))
        XCTAssertThrowsError(try NavigationGraph(nodes: ns, edges: es).shortestRoute(from: .node("A"), to: "U"))
    }

    func testManeuversLeftRight() throws {
        // East 10 m, then north (left), then east (right).
        let ns = [node("A", 0, 0), node("B", 10, 0), node("C", 10, 10), node("D", 20, 10)]
        let es = [NavigationEdge(id: "1", fromNodeId: "A", toNodeId: "B", weightMeters: 10),
                  NavigationEdge(id: "2", fromNodeId: "B", toNodeId: "C", weightMeters: 10),
                  NavigationEdge(id: "3", fromNodeId: "C", toNodeId: "D", weightMeters: 10)]
        let r = try NavigationGraph(nodes: ns, edges: es).shortestRoute(from: .node("A"), to: "D")
        XCTAssertEqual(r.maneuvers.map(\.kind), [.depart, .left, .right, .arrive])
        XCTAssertEqual(r.maneuvers[1].distanceFromStartMeters, 10, accuracy: 1e-9)
        XCTAssertEqual(ManeuverBuilder.classify(turnRadians: 0.1), .straight)
        XCTAssertEqual(ManeuverBuilder.classify(turnRadians: -0.7), .slightRight)
        XCTAssertEqual(ManeuverBuilder.classify(turnRadians: 3.0), .uTurn)
    }

    func testRouteProgress() throws {
        let ns = [node("A", 0, 0), node("B", 10, 0), node("C", 10, 10)]
        let es = [NavigationEdge(id: "1", fromNodeId: "A", toNodeId: "B", weightMeters: 10),
                  NavigationEdge(id: "2", fromNodeId: "B", toNodeId: "C", weightMeters: 10)]
        let r = try NavigationGraph(nodes: ns, edges: es).shortestRoute(from: .node("A"), to: "C")
        let p = try XCTUnwrap(RouteProgress.compute(route: r, position: Vec2(4, 0.5)))
        XCTAssertEqual(p.alongRouteMeters, 4, accuracy: 1e-9)
        XCTAssertEqual(p.crossTrackMeters, 0.5, accuracy: 1e-9)
        XCTAssertEqual(p.remainingMeters, 16, accuracy: 1e-9)
        XCTAssertEqual(p.nextManeuver?.kind, .left)
        XCTAssertEqual(p.distanceToNextManeuverMeters!, 6, accuracy: 1e-9)
        // Monotonic matching: with minSegment 1 the earlier segment is not considered.
        XCTAssertEqual(RouteProgress.compute(route: r, position: Vec2(4, 0.5), minSegment: 1)?.segmentIndex, 1)
    }

    func testRouteComputeIsFast() throws {
        // 40x40 grid, ~3k edges. Target <100 ms on device; generous on CI.
        var ns: [NavigationNode] = [], es: [NavigationEdge] = []
        for i in 0..<40 { for j in 0..<40 { ns.append(node("\(i)-\(j)", Double(i) * 3, Double(j) * 3)) } }
        for i in 0..<40 { for j in 0..<40 {
            if i < 39 { es.append(NavigationEdge(id: "h\(i)-\(j)", fromNodeId: "\(i)-\(j)", toNodeId: "\(i+1)-\(j)", weightMeters: 3)) }
            if j < 39 { es.append(NavigationEdge(id: "v\(i)-\(j)", fromNodeId: "\(i)-\(j)", toNodeId: "\(i)-\(j+1)", weightMeters: 3)) }
        } }
        let g = NavigationGraph(nodes: ns, edges: es)
        _ = try g.shortestRoute(from: .node("0-0"), to: "39-39") // warm-up (cold simulators are slow)
        let t0 = Date()
        let r = try g.shortestRoute(from: .node("0-0"), to: "39-39")
        XCTAssertLessThan(Date().timeIntervalSince(t0), 0.1)
        XCTAssertEqual(r.distanceMeters, 78 * 3, accuracy: 1e-6)
    }
}

import XCTest
@testable import TerpFinderCore

final class RouteLegsTests: XCTestCase {
    func graph() -> NavigationGraph {
        func n(_ id: String, _ f: String, _ x: Double, _ y: Double, _ t: NodeType = .hallway) -> NavigationNode {
            NavigationNode(id: id, floorId: f, xMeters: x, yMeters: y, nodeType: t)
        }
        func e(_ id: String, _ a: String, _ b: String, _ w: Double, _ t: EdgeType = .hallway) -> NavigationEdge {
            NavigationEdge(id: id, fromNodeId: a, toNodeId: b, weightMeters: w, edgeType: t)
        }
        let nodes = [n("a1", "A", 0, 0), n("a2", "A", 10, 0), n("as", "A", 10, 5, .staircase), n("a3", "A", 20, 0),
                     n("b1", "B", 0, 0), n("b2", "B", 10, 0), n("bs", "B", 10, 5, .staircase), n("b3", "B", 20, 0)]
        let edges = [e("a12", "a1", "a2", 10), e("a2s", "a2", "as", 5), e("a23", "a2", "a3", 10),
                     e("b12", "b1", "b2", 10), e("b2s", "b2", "bs", 5), e("b23", "b2", "b3", 10),
                     e("st", "as", "bs", 6, .staircase)]
        return NavigationGraph(nodes: nodes, edges: edges, policy: RoutingPolicy(allowCrossFloor: true))
    }

    func testSplitTwoFloors() throws {
        let g = graph()
        let r = try g.shortestRoute(from: .node("a1"), to: "b3")
        let legs = RouteLegs.split(r, graph: g)
        XCTAssertEqual(legs.count, 2)
        XCTAssertEqual(legs.map(\.floorId), ["A", "B"])
        XCTAssertEqual(legs.map(\.exitsViaStairs), [true, false])
        XCTAssertEqual(legs[0].nextFloorId, "B")
        XCTAssertNil(legs[1].nextFloorId)
        XCTAssertEqual(legs[0].route.nodeIds, ["a1", "a2", "as"])
        XCTAssertEqual(legs[0].route.edgeIds, ["a12", "a2s"])
        XCTAssertEqual(legs[0].route.distanceMeters, 15, accuracy: 1e-9)
        XCTAssertEqual(legs[1].route.nodeIds, ["bs", "b2", "b3"])
        XCTAssertEqual(legs[1].route.edgeIds, ["b2s", "b23"])
        XCTAssertEqual(legs[1].route.distanceMeters, 15, accuracy: 1e-9)
        for l in legs { XCTAssertEqual(l.route.maneuvers.last?.kind, .arrive); XCTAssertEqual(l.route.maneuvers.first?.kind, .depart) }
        XCTAssertEqual(legs[0].route.maneuvers.last?.nodeId, "as")
    }

    func testSingleFloorAndVirtualStart() throws {
        let g = graph()
        let r = try g.shortestRoute(from: .node("a1"), to: "a3")
        XCTAssertEqual(RouteLegs.split(r, graph: g).count, 1)
        let v = try g.shortestRoute(from: .onEdge(edgeId: "a12", fraction: 0.5), to: "b3")
        let legs = RouteLegs.split(v, graph: g)
        XCTAssertEqual(legs.map(\.floorId), ["A", "B"])
        XCTAssertEqual(legs[0].route.nodeIds.first, RouteStart.virtualNodeID)
        XCTAssertEqual(legs[0].route.distanceMeters, 10, accuracy: 1e-9)
    }

    func testFollowerSetProgress() throws {
        let g = graph()
        let r = try g.shortestRoute(from: .node("a1"), to: "a3")   // 20 m straight
        var f = RouteFollower(route: r)
        f.step(strideMeters: 0.7)
        f.setProgress(12)
        XCTAssertEqual(f.alongMeters, 12, accuracy: 1e-9)
        XCTAssertEqual(f.stepCount, 1)
        f.setProgress(99)
        XCTAssertEqual(f.alongMeters, f.totalMeters, accuracy: 1e-9)
        f.setProgress(-3)
        XCTAssertEqual(f.alongMeters, 0)

        // Corners: passedTurns follows progress.
        let ds = try DatasetCodec.syntheticFixture()
        let route = try NavigationPlanner.route(in: ds, from: .node("syn-n-s101"), to: ds.room("syn-r-s120")!)
        var f2 = RouteFollower(route: route)
        f2.setProgress(20)
        XCTAssertEqual(f2.passedTurns, 1)
        XCTAssertEqual(f2.nextTurn?.kind, .right)
        f2.setProgress(5)
        XCTAssertEqual(f2.passedTurns, 0)
    }
}

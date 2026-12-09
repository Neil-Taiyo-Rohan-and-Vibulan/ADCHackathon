import XCTest
@testable import TerpFinderCore

final class NavigationTests: XCTestCase {
    func testCatalogIncludesSyntheticAndSortsRooms() throws {
        let all = BuildingCatalog.bundled()
        let syn = try XCTUnwrap(all.first { $0.isSynthetic })
        XCTAssertEqual(syn.publicRooms.map(\.roomNumber), ["S101", "S103", "S110", "S120"])
    }

    func testArrival() throws {
        let p = RouteProgress(alongRouteMeters: 39, crossTrackMeters: 0.5, remainingMeters: 1, segmentIndex: 0,
                              nextManeuver: nil, distanceToNextManeuverMeters: nil)
        XCTAssertTrue(ArrivalPolicy.hasArrived(p))
        var far = p; far.crossTrackMeters = 5
        XCTAssertFalse(ArrivalPolicy.hasArrived(far))
    }

    func testGuidanceTargetsAndTurnSigns() throws {
        let ds = try DatasetCodec.syntheticFixture()
        let route = try NavigationPlanner.route(in: ds, from: .node("syn-n-s101"), to: ds.room("syn-r-s120")!)
        // (10,0) -> (20,0) -> (20,20) -> (30,20). Standing at (12,0) facing east: target 5 m ahead, dead ahead.
        func g(_ p: Vec2, _ h: Double) -> Guidance { Guidance.compute(route: route, progress: RouteProgress.compute(route: route, position: p)!,
                                                                      userMapPosition: p, userMapHeading: h)! }
        let a = g(Vec2(12, 0), 0)
        XCTAssertEqual(a.target.x, 17, accuracy: 1e-9); XCTAssertEqual(a.relativeBearing, 0, accuracy: 1e-9); XCTAssertTrue(a.isFacingTarget)
        // 3 m before the corner: aim at the corner, not through the wall.
        XCTAssertEqual(g(Vec2(17, 0), 0).target, Vec2(20, 0))
        // At the corner facing east: target is up the north corridor -> turn LEFT (positive).
        let c = g(Vec2(19.6, 0), 0)
        XCTAssertEqual(c.target.y, 5, accuracy: 1e-6); XCTAssertGreaterThan(c.relativeBearing, 1.0)
        // In the north corridor near the top, facing north: next turn is right (negative) at the corner.
        let d = g(Vec2(20, 19.5), .pi / 2)
        XCTAssertLessThan(d.relativeBearing, -1.0)
    }
}

final class JohnsonWhittleDraftTests: XCTestCase {
    func testDraftLoadsValidatesAndEveryRoomIsReachable() throws {
        let jw = try XCTUnwrap(BuildingCatalog.bundled().first { $0.building.id == "jw" }, "draft missing or invalid")
        XCTAssertNotNil(jw.notice)
        let from = try XCTUnwrap(jw.publicRooms.first { $0.roomNumber == "1255" })
        let route = try NavigationPlanner.route(in: jw, from: .node(from.doorwayNodeId), to: jw.room("jw-r-1139")!)
        XCTAssertGreaterThan(route.distanceMeters, 50)
        for room in jw.publicRooms {
            XCTAssertNoThrow(try NavigationPlanner.route(in: jw, from: .node(from.doorwayNodeId), to: room), room.roomNumber)
        }
        // Every room's doorway can host the tracker (has a real hallway attached).
        let graph = NavigationGraph(dataset: jw, floorId: from.floorId)
        for room in jw.publicRooms {
            XCTAssertNotNil(GraphTracker(graph: graph, startNodeId: room.doorwayNodeId, compass: CompassModel(northMapHeading: .pi / 2)), room.roomNumber)
        }
    }
}

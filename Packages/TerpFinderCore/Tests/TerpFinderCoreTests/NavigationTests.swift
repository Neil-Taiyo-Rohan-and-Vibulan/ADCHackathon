import XCTest
@testable import TerpFinderCore

final class NavigationTests: XCTestCase {
    func testCatalogIncludesSyntheticAndSortsRooms() throws {
        let all = BuildingCatalog.bundled()
        let syn = try XCTUnwrap(all.first { $0.isSynthetic })
        XCTAssertEqual(syn.publicRooms.map(\.roomNumber), ["S101", "S103", "S110", "S120"])
    }

    func testCheckpointCalibrationThenRouteInARSpace() throws {
        let ds = try DatasetCodec.syntheticFixture()
        let cp = ds.checkpoints.first { $0.id == "syn-c-s101" }!   // stand (10,0) facing +Y
        let sid = UUID()
        // Phone at AR (0,0) facing AR heading 0 (+X): map +Y == AR +X.
        let cal = try Calibration.fromCheckpoint(cp, cameraARPosition: .zero, cameraARHeading: 0, arSessionId: sid)
        XCTAssertTrue(cal.isValid(for: sid)); XCTAssertFalse(cal.isValid(for: UUID()))
        let ar = cal.transform.apply(Vec2(20, 0)) // 10 m east on map == to the user's right == AR -Y
        XCTAssertEqual(ar.x, 0, accuracy: 1e-4); XCTAssertEqual(ar.y, -10, accuracy: 1e-4)
        let route = try NavigationPlanner.route(in: ds, from: cp, to: ds.room("syn-r-s120")!)
        XCTAssertEqual(route.distanceMeters, 40, accuracy: 1e-6)
    }

    func testArrowLayoutSpacingLookaheadAndCorners() throws {
        let ds = try DatasetCodec.syntheticFixture()
        let cp = ds.checkpoints.first { $0.id == "syn-c-s101" }!
        let route = try NavigationPlanner.route(in: ds, from: cp, to: ds.room("syn-r-s120")!)
        // Route: (10,0) -> (20,0) left turn -> (20,20) right turn -> (30,20).
        let arrows = ArrowLayout.arrows(route: route, alongMeters: 0)
        XCTAssertEqual(arrows.map { $0.position.x }, [11.5, 14, 16.5, 19, 20, 20], "\(arrows)")
        XCTAssertEqual(arrows.first!.headingRadians, 0, accuracy: 1e-9)
        XCTAssertEqual(arrows.last!.headingRadians, .pi / 2, accuracy: 1e-9)
        XCTAssertTrue(arrows.allSatisfy { $0.position.distance(to: Vec2(20, 0)) >= 1.0 - 1e-9 })
        XCTAssertTrue(ArrowLayout.arrows(route: route, alongMeters: 40).isEmpty)
    }

    func testArrival() throws {
        let p = RouteProgress(alongRouteMeters: 39, crossTrackMeters: 0.5, remainingMeters: 1, segmentIndex: 0,
                              nextManeuver: nil, distanceToNextManeuverMeters: nil)
        XCTAssertTrue(ArrivalPolicy.hasArrived(p))
        var far = p; far.crossTrackMeters = 5
        XCTAssertFalse(ArrivalPolicy.hasArrived(far))
    }
}

final class JohnsonWhittleDraftTests: XCTestCase {
    func testDraftLoadsValidatesAndRoutesEndToEnd() throws {
        let jw = try XCTUnwrap(BuildingCatalog.bundled().first { $0.building.id == "jw" }, "draft missing or invalid")
        XCTAssertNotNil(jw.notice)
        XCTAssertFalse(jw.publicRooms.isEmpty)
        let from = jw.checkpoints.first { $0.signText == "1255" }!
        let route = try NavigationPlanner.route(in: jw, from: from, to: jw.room("jw-r-1139")!)
        XCTAssertGreaterThan(route.distanceMeters, 50)
        XCTAssertEqual(route.maneuvers.first?.kind, .depart)
    }
}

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
        XCTAssertEqual(route.maneuvers.first?.kind, .depart)        // Every room must be reachable from every sign (catches broken hallway links).
        for room in jw.publicRooms {
            XCTAssertNoThrow(try NavigationPlanner.route(in: jw, from: from, to: room), room.roomNumber)
        }
    }
}

final class WallCalibrationAndGuidanceTests: XCTestCase {
    func cp() throws -> Checkpoint { try DatasetCodec.syntheticFixture().checkpoints.first { $0.id == "syn-c-s101" }! }

    func testWallCalibrationIgnoresHowUserStands() throws {
        // S101 sign on the north wall of an east-west corridor; wall normal (out of wall) = -Y on the map.
        let c = try cp()
        XCTAssertEqual(c.wallNormalHeading, -.pi / 2, accuracy: 1e-4)
        let truth = RigidTransform2D(theta: 0.8, translation: Vec2(5, -2))
        let signAR = truth.apply(c.signPosition)
        let normalAR = truth.arHeading(fromMap: c.wallNormalHeading)
        let cal = try Calibration.fromWall(c, signARPosition: signAR, wallNormalARHeading: normalAR, arSessionId: UUID())
        XCTAssertEqual(cal.transform.theta, 0.8, accuracy: 1e-4)
        let p = Vec2(33, 7)
        XCTAssertLessThan(cal.transform.apply(p).distance(to: truth.apply(p)), 1e-3)
    }

    func testTwoSignCalibration() throws {
        let ds = try DatasetCodec.syntheticFixture()
        let a = ds.checkpoints.first { $0.id == "syn-c-s101" }!, b = ds.checkpoints.first { $0.id == "syn-c-s103" }!
        let truth = RigidTransform2D(theta: -2.0, translation: Vec2(1, 1))
        let cal = try Calibration.fromTwoSigns(first: (a, truth.apply(a.signPosition)), second: (b, truth.apply(b.signPosition)),
                                               arSessionId: UUID())
        XCTAssertEqual(cal.transform.theta, -2.0, accuracy: 1e-6)
    }

    func testWalkRefinementFixesARotatedCalibration() throws {
        let c = try cp()
        let truth = RigidTransform2D(theta: 0.3, translation: Vec2(2, 2))
        // Bad calibration: rotated 40 degrees wrong, but anchored correctly at the sign.
        let pivotAR = truth.apply(c.signPosition)
        let badTheta = 0.3 + 40 * Double.pi / 180
        var bad = Calibration(transform: RigidTransform2D(theta: badTheta, translation: pivotAR - c.signPosition.rotated(by: badTheta)),
                              checkpointId: c.id, arSessionId: UUID(), timestamp: Date())
        // User really walks 6 m east along the corridor (map +X).
        let start = truth.apply(Vec2(10, 0)), end = truth.apply(Vec2(16, 0))
        bad = try XCTUnwrap(bad.refinedByWalk(arStart: start, arEnd: end, mapDirection: 0, pivotMap: c.signPosition))
        XCTAssertEqual(bad.transform.theta, 0.3, accuracy: 1e-6)
        XCTAssertNil(bad.refinedByWalk(arStart: start, arEnd: truth.apply(Vec2(11, 0)), mapDirection: 0, pivotMap: c.signPosition))
        XCTAssertNil(bad.refinedByWalk(arStart: start, arEnd: truth.apply(Vec2(10, 6)), mapDirection: 0, pivotMap: c.signPosition))
    }

    func testPointingHeadingUprightAndFlat() {
        // Upright, looking along AR -Z: forward (0,0,-1), screen up (0,1,0) -> heading +pi/2.
        XCTAssertEqual(ARProjection.pointingHeading(forward: (0, 0, -1), screenUp: (0, 1, 0))!, .pi / 2, accuracy: 1e-9)
        // Flat on the hand, top of phone toward +X: forward points down, screen up = (1,0,0) -> heading 0.
        XCTAssertEqual(ARProjection.pointingHeading(forward: (0, -1, 0), screenUp: (1, 0, 0))!, 0, accuracy: 1e-9)
        // Tilted 45 degrees toward +X: both agree.
        let r = 0.5.squareRoot()
        XCTAssertEqual(ARProjection.pointingHeading(forward: (r, -r, 0), screenUp: (r, r, 0))!, 0, accuracy: 1e-9)
    }

    func testGuidanceTargetsAndTurnSigns() throws {
        let ds = try DatasetCodec.syntheticFixture()
        let route = try NavigationPlanner.route(in: ds, from: ds.checkpoints.first { $0.id == "syn-c-s101" }!, to: ds.room("syn-r-s120")!)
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

final class AdaptiveNavigationTests: XCTestCase {
    let ds = try! DatasetCodec.syntheticFixture()
    func cp(_ id: String) -> Checkpoint { ds.checkpoints.first { $0.id == id }! }

    func testToARAndToMapRoundTripWithScale() {
        var c = Calibration(transform: RigidTransform2D(theta: 1.1, translation: Vec2(3, -2)), checkpointId: "x",
                            arSessionId: UUID(), timestamp: Date())
        c.scale = 0.8
        let p = Vec2(12, 7)
        XCTAssertLessThan(c.toMap(c.toAR(p)).distance(to: p), 1e-9)
    }

    func testTwoSignsLearnsScale() throws {
        // True world is 0.8x the plan's distances.
        let a = cp("syn-c-s101"), b = cp("syn-c-s103")
        let truth = RigidTransform2D(theta: 0.5, translation: Vec2(1, 2))
        let cal = try Calibration.fromTwoSigns(first: (a, truth.apply(a.signPosition * 0.8)),
                                               second: (b, truth.apply(b.signPosition * 0.8)), arSessionId: UUID())
        XCTAssertEqual(cal.scale, 0.8, accuracy: 1e-9)
        XCTAssertLessThan(cal.toAR(Vec2(20, 20)).distance(to: truth.apply(Vec2(20, 20) * 0.8)), 1e-6)
    }

    func testTurnDetectorFindsCornerAndIgnoresStraightWalking() {
        var d = TurnDetector()
        var events: [TurnEvent] = []
        // Walk east 8 m then north 6 m (left turn) in 0.3 m steps, with slight wobble.
        var x = 0.0
        while x <= 8 { if let e = d.add(Vec2(x, sin(x) * 0.05)) { events.append(e) }; x += 0.3 }
        var y = 0.3
        while y <= 6 { if let e = d.add(Vec2(8, y)) { events.append(e) }; y += 0.3 }
        XCTAssertEqual(events.count, 1)
        XCTAssertGreaterThan(events[0].angle, 1.2)
        XCTAssertLessThan(events[0].arPoint.distance(to: Vec2(8, 0)), 0.8)
        var s = TurnDetector()
        XCTAssertTrue((0..<60).compactMap { s.add(Vec2(Double($0) * 0.3, 0)) }.isEmpty)
    }

    /// Simulates the field problem: map scale 25% too large and a 20-degree heading error. The user
    /// physically reaches the corner "early"; turn snapping must move them onto the next corridor.
    func testTurnSnappingFixesLatePromptsAndScale() throws {
        let start = cp("syn-c-s101")
        let route = try NavigationPlanner.route(in: ds, from: start, to: ds.room("syn-r-s120")!)
        // Real world: map * 0.8, rotated 0.3 rad. Bad calibration: scale 1, rotation off by 20 deg.
        let truth = RigidTransform2D(theta: 0.3, translation: Vec2(5, 5))
        let real = { (m: Vec2) in truth.apply(m * 0.8) }
        let bad = RigidTransform2D(theta: 0.3 + 20 * .pi / 180, translation: .zero)
        var cal = Calibration(transform: RigidTransform2D(theta: bad.theta, translation: real(start.signPosition) - start.signPosition.rotated(by: bad.theta)),
                              checkpointId: start.id, arSessionId: UUID(), timestamp: Date())
        // Walk the real corridor: (10,0) -> (20,0) -> north to (20,6).
        var det = TurnDetector(); var ev: TurnEvent?
        for i in 0...40 { if let e = det.add(real(Vec2(10 + Double(i) * 0.25, 0))) { ev = e } }
        for i in 1...24 { if let e = det.add(real(Vec2(20, Double(i) * 0.25))) { ev = e } }
        let e = try XCTUnwrap(ev)
        // Before correction the app thinks the user is short of the corner (late prompt).
        let before = RouteProgress.compute(route: route, position: cal.toMap(e.arPoint))!
        XCTAssertLessThan(before.alongRouteMeters, 9)
        let vi = try XCTUnwrap(cal.matchTurn(e, route: route, alongMeters: before.alongRouteMeters))
        XCTAssertEqual(route.positions[vi], Vec2(20, 0))
        cal = cal.corrected(byTurn: e, atVertex: route.positions[vi], mapHeadingAfter: .pi / 2,
                            anchor: (map: start.signPosition, ar: real(start.signPosition)))
        // After: standing 3 m up the north corridor really = map (20, 3.75); progress is now on segment 2.
        let now = RouteProgress.compute(route: route, position: cal.toMap(real(Vec2(20, 6))))!
        XCTAssertEqual(now.segmentIndex, 1)
        XCTAssertLessThan(cal.toMap(real(Vec2(20, 6))).distance(to: Vec2(20, 6)), 1.5)
        XCTAssertEqual(cal.transform.theta, 0.3, accuracy: 0.05)
        XCTAssertLessThan(cal.scale, 1.0)
    }

    func testRouteCheckpointsAlongRoute() throws {
        let route = try NavigationPlanner.route(in: ds, from: cp("syn-c-s101"), to: ds.room("syn-r-s120")!)
        let rc = RouteCheckpoints.along(route, checkpoints: ds.checkpoints)
        // Route passes S110's door (east side while walking north => on the user's right).
        let s110 = try XCTUnwrap(rc.first { $0.checkpoint.id == "syn-c-s110" })
        XCTAssertFalse(s110.onLeft)
        XCTAssertFalse(rc.contains { $0.checkpoint.id == "syn-c-s101" }) // start excluded
        XCTAssertFalse(rc.contains { $0.checkpoint.id == "syn-c-s120" }) // destination excluded
    }
}

final class HallwaySnapTests: XCTestCase {
    func testSnapFixesRotationErrorFromWalkingAlongAHallway() throws {
        let ds = try DatasetCodec.syntheticFixture()
        let graph = NavigationGraph(dataset: ds, floorId: ds.floors[0].id)
        let c = ds.checkpoints.first { $0.id == "syn-c-s101" }!
        let truth = RigidTransform2D(theta: 1.0, translation: Vec2(3, 4))
        // Calibration 35 degrees off, anchored correctly at the sign.
        let badTheta = 1.0 - 35 * Double.pi / 180
        var cal = Calibration(transform: RigidTransform2D(theta: badTheta, translation: truth.apply(c.signPosition) - c.signPosition.rotated(by: badTheta)),
                              checkpointId: c.id, arSessionId: UUID(), timestamp: Date())
        // User walks 4 m east along the corridor (map (10,0) -> (14,0)).
        let (fixed, corr) = try XCTUnwrap(cal.snappedToHallway(arStart: truth.apply(Vec2(10, 0)), arEnd: truth.apply(Vec2(14, 0)), graph: graph))
        XCTAssertEqual(corr, -35 * .pi / 180, accuracy: 1e-6)
        XCTAssertEqual(fixed.transform.theta, 1.0, accuracy: 1e-6)
        cal = fixed
        // A later straight walk along the same hallway needs no correction.
        let again = try XCTUnwrap(cal.snappedToHallway(arStart: truth.apply(Vec2(14, 0)), arEnd: truth.apply(Vec2(17, 0)), graph: graph))
        XCTAssertEqual(again.correction, 0, accuracy: 1e-6)
    }

    func testSnapPivotingAtSignAlsoFixesPosition() throws {
        let ds = try DatasetCodec.syntheticFixture()
        let graph = NavigationGraph(dataset: ds, floorId: ds.floors[0].id)
        let c = ds.checkpoints.first { $0.id == "syn-c-s101" }!
        let truth = RigidTransform2D(theta: 0.3, translation: Vec2(-2, 5))
        let badTheta = 0.3 + 25 * Double.pi / 180
        let cal = Calibration(transform: RigidTransform2D(theta: badTheta, translation: truth.apply(c.signPosition) - c.signPosition.rotated(by: badTheta)),
                              checkpointId: c.id, arSessionId: UUID(), timestamp: Date())
        let end = truth.apply(Vec2(14, 0))
        let (fixed, _) = try XCTUnwrap(cal.snappedToHallway(arStart: truth.apply(Vec2(10, 0)), arEnd: end, graph: graph, pivotMap: c.signPosition))
        XCTAssertEqual(fixed.toMap(end).distance(to: Vec2(14, 0)), 0, accuracy: 1e-6)
    }

    func testNoSnapForShortWalksOrHugeErrors() throws {
        let ds = try DatasetCodec.syntheticFixture()
        let graph = NavigationGraph(dataset: ds, floorId: ds.floors[0].id)
        let cal = Calibration(transform: .identity, checkpointId: "x", arSessionId: UUID(), timestamp: Date())
        XCTAssertNil(cal.snappedToHallway(arStart: Vec2(10, 0), arEnd: Vec2(11, 0), graph: graph))
        // Walking diagonally (45+ degrees off every hallway) must not snap.
        XCTAssertNil(cal.snappedToHallway(arStart: Vec2(10, 0), arEnd: Vec2(12.2, 2.2), graph: graph, maxCorrection: .pi / 6))
    }
}

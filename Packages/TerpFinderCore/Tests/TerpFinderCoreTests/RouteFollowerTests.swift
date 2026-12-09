import XCTest
@testable import TerpFinderCore

final class RouteFollowerTests: XCTestCase {
    // Synthetic route S101 (10,0) -> x1 (20,0) LEFT -> S110 (20,10) -> ne (20,20) RIGHT -> S120 (30,20). 40 m.
    func makeFollower() throws -> RouteFollower {
        let ds = try DatasetCodec.syntheticFixture()
        let route = try NavigationPlanner.route(in: ds, from: .node("syn-n-s101"), to: ds.room("syn-r-s120")!)
        return RouteFollower(route: route)
    }

    func testTurnsAndGeometry() throws {
        let f = try makeFollower()
        XCTAssertEqual(f.totalMeters, 40, accuracy: 1e-9)
        XCTAssertEqual(f.turns.map(\.kind), [.left, .right])
        XCTAssertEqual(f.turns.map(\.alongMeters), [10, 30])
        XCTAssertEqual(f.point(at: 15).y, 5, accuracy: 1e-9)
        XCTAssertEqual(f.heading(at: 5), 0, accuracy: 1e-9)
        XCTAssertEqual(f.heading(at: 15), .pi / 2, accuracy: 1e-9)
        XCTAssertEqual(f.remainingPolyline(from: 15).first, Vec2(20, 5))
        XCTAssertEqual(f.remainingPolyline(from: 15).count, 4)
    }

    func testStepsAdvanceAndArrive() throws {
        var f = try makeFollower()
        for _ in 0..<10 { f.step(strideMeters: 0.7) }
        XCTAssertEqual(f.alongMeters, 7, accuracy: 1e-9)
        XCTAssertEqual(f.nextTurn?.kind, .left)
        XCTAssertEqual(f.distanceToNextTurn ?? -1, 3, accuracy: 1e-9)
        for _ in 0..<100 { f.step(strideMeters: 0.7) }
        XCTAssertEqual(f.alongMeters, 40, accuracy: 1e-9)
        XCTAssertTrue(f.hasArrived)
    }

    func testGyroTurnSnapsToCornerAndLearnsStride() throws {
        var f = try makeFollower()
        // Real strides are longer than counted: user reaches the corner after 8 m counted.
        for _ in 0..<16 { f.step(strideMeters: 0.5) }
        XCTAssertEqual(f.alongMeters, 8, accuracy: 1e-9)
        XCTAssertNil(f.turnDetected(angle: -.pi / 2))                 // wrong direction: ignored
        XCTAssertEqual(f.turnDetected(angle: .pi / 2)?.kind, .left)
        XCTAssertEqual(f.alongMeters, 10, accuracy: 1e-9)
        XCTAssertGreaterThan(f.strideScale, 1)
        XCTAssertEqual(f.nextTurn?.kind, .right)
        XCTAssertNil(f.turnDetected(angle: .pi / 2))                  // the left corner can't match twice
    }

    func testTurnFarFromAnyCornerIsIgnored() throws {
        var f = try makeFollower()
        f.step(strideMeters: 0.5)
        XCTAssertNil(f.turnDetected(angle: -.pi / 2))   // the right turn is 29.5 m ahead
        XCTAssertEqual(f.alongMeters, 0.5, accuracy: 1e-9)
    }

    func testStartTurnFromFacingTheDoor() throws {
        let f = try makeFollower()
        // First hallway runs east (0). Facing a door on the north wall (pi/2): turn right (negative).
        XCTAssertEqual(f.startTurn(facing: .pi / 2), -.pi / 2, accuracy: 1e-9)
        XCTAssertEqual(f.startTurn(facing: -.pi / 2), .pi / 2, accuracy: 1e-9)
    }
}

final class YawTurnDetectorTests: XCTestCase {
    func run(_ yaw: (Double) -> Double, seconds: Double = 6) -> [Double] {
        var d = YawTurnDetector()
        var out: [Double] = []
        for i in 0..<Int(seconds * 50) {
            let t = Double(i) / 50
            if let a = d.add(yaw: normalizeAngle(yaw(t)), time: t) { out.append(a) }
        }
        return out
    }

    func testLeftTurnDetectedOnce() {
        // Straight with sway, then a 90 degree left turn over 1.5 s, then straight.
        let turns = run { t in
            let sway = 0.08 * sin(2 * .pi * 1 * t)
            let turn = t < 2 ? 0 : (t > 3.5 ? Double.pi / 2 : (t - 2) / 1.5 * .pi / 2)
            return 3.0 + turn + sway
        }
        XCTAssertEqual(turns.count, 1)
        XCTAssertEqual(turns.first ?? 0, .pi / 2, accuracy: 0.15)
    }

    func testRightTurnAcrossWrapAround() {
        let turns = run { t in .pi - 0.1 + (t < 2 ? 0 : -min(1, (t - 2) / 1.5) * .pi / 2) * -1 }
        XCTAssertEqual(turns.count, 1)   // crosses +pi -> -pi without a fake 360 degree turn
        XCTAssertEqual(abs(turns.first ?? 0), .pi / 2, accuracy: 0.15)
    }

    func testSwayAloneIsNotATurn() {
        XCTAssertTrue(run { t in 0.2 * sin(2 * .pi * 0.8 * t) }.isEmpty)
    }
}

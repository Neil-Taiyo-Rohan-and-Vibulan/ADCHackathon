import XCTest
@testable import TerpFinderCore

final class ARRouteTrackerTests: XCTestCase {
    struct RNG { var s: UInt64 = 12345
        mutating func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 11) / Double(1 << 53) * 2 - 1 }
    }
    let theta = 1.1
    let t0 = Vec2(5, -3)
    var follower: RouteFollower!
    var rng = RNG()

    override func setUpWithError() throws {
        let ds = try DatasetCodec.syntheticFixture()
        let route = try NavigationPlanner.route(in: ds, from: .node("syn-n-s101"), to: ds.room("syn-r-s120")!)
        follower = RouteFollower(route: route)
    }

    func ar(_ s: Double, extraRot: Double = 0, noise: Bool = true) -> Vec2 {
        let m = follower.point(at: s)
        var p = m.rotated(by: theta + extraRot * s / 10) + t0
        if noise { p = p + Vec2(rng.next() * 0.05, rng.next() * 0.05) }
        return p
    }

    /// Walks true distance from..to (step 5 cm), feeding the tracker; returns max |error|.
    @discardableResult
    func walk(_ tr: inout ARRouteTracker, from: Double, to: Double, drift: Double = 0, skip: Double = 0) -> Double {
        var worst = 0.0
        let n = Int(abs(to - from) / 0.05)
        for i in 1...max(n, 1) {
            let s = from + (to - from) * Double(i) / Double(max(n, 1))
            tr.update(arPosition: ar(s, extraRot: drift))
            if abs(s - from) > skip { worst = max(worst, abs(tr.alongMeters - s)) }
        }
        return worst
    }

    func testAlignsAndTracksThroughCorners() {
        var tr = ARRouteTracker(route: follower.route)
        tr.update(arPosition: ar(0))
        let e1 = walk(&tr, from: 0, to: 2.3)
        XCTAssertTrue(tr.isAligned)
        XCTAssertEqual(normalizeAngle(tr.theta! - theta), 0, accuracy: 2 * .pi / 180)
        XCTAssertLessThan(e1, 0.3)
        XCTAssertLessThan(walk(&tr, from: 2.3, to: 40), 0.3)
        XCTAssertEqual(tr.alongMeters, 40, accuracy: 0.3)
        XCTAssertFalse(tr.movingBackward)
    }

    func testWalkingBackward() {
        var tr = ARRouteTracker(route: follower.route)
        tr.update(arPosition: ar(0))
        walk(&tr, from: 0, to: 14)
        let before = tr.alongMeters
        XCTAssertLessThan(walk(&tr, from: 14, to: 11), 0.4)
        XCTAssertEqual(before - tr.alongMeters, 3, accuracy: 0.4)
        XCTAssertTrue(tr.movingBackward)
        walk(&tr, from: 11, to: 16)
        XCTAssertFalse(tr.movingBackward)
        XCTAssertEqual(tr.alongMeters, 16, accuracy: 0.4)
    }

    func testRotationalDriftIsCorrected() {
        // Heading error grows 4 deg per 10 m of walking: integrate steps rotated by the accumulated error.
        var tr = ARRouteTracker(route: follower.route)
        var p = ar(0, noise: false)
        tr.update(arPosition: p)
        var prev = follower.point(at: 0)
        var worst = 0.0
        let k = 4 * Double.pi / 180 / 10
        for i in 1...800 {
            let s = Double(i) * 0.05
            let m = follower.point(at: s)
            p = p + (m - prev).rotated(by: theta + k * s)
            prev = m
            tr.update(arPosition: p + Vec2(rng.next() * 0.05, rng.next() * 0.05))
            if s > 2.5 { worst = max(worst, abs(tr.alongMeters - s)) }
        }
        XCTAssertLessThan(worst, 0.6)
    }

    func testInterruptionResumes() {
        var tr = ARRouteTracker(route: follower.route)
        tr.update(arPosition: ar(0))
        walk(&tr, from: 0, to: 15)
        let a = tr.alongMeters
        tr.trackingInterrupted()
        // After resume the AR frame is new (jump), but only the first point re-anchors.
        let jump = Vec2(40, 17)
        tr.update(arPosition: ar(15) + jump)
        XCTAssertEqual(tr.alongMeters, a, accuracy: 0.05)
        for i in 1...100 { tr.update(arPosition: ar(15 + Double(i) * 0.05) + jump) }
        XCTAssertEqual(tr.alongMeters, a + 5, accuracy: 0.4)
    }

    func testInitialWiggleDoesNotGiveBadTheta() {
        var tr = ARRouteTracker(route: follower.route)
        // Zig-zag within the first ~3 m of the first corridor (AR frame rotated), then straight.
        let zig: [Vec2] = [Vec2(0, 0), Vec2(0.5, 0.6), Vec2(0, 1.2), Vec2(0.5, 1.8), Vec2(0, 2.4), Vec2(0.4, 3.0)]
        var pts: [Vec2] = []
        for i in 0..<(zig.count - 1) {
            for k in 0..<10 { pts.append(zig[i] + (zig[i + 1] - zig[i]) * (Double(k) / 10)) }
        }
        for p in pts { tr.update(arPosition: (follower.point(at: 0) + p).rotated(by: theta) + t0) }
        if let th = tr.theta { XCTAssertEqual(normalizeAngle(th - theta), 0, accuracy: 0.3) }   // wiggle leans ~ +/-40 deg at worst only if aligned
        // Now walk straight along the route from where the wiggle ended.
        XCTAssertFalse(tr.isAligned)
        let base = follower.point(at: 0) + Vec2(0.4, 3.0)
        _ = base
        // Straight walk in true route direction (heading 0 in map).
        let start = (follower.point(at: 0) + Vec2(0.4, 3.0))
        for i in 0...120 {
            let m = start + Vec2(Double(i) * 0.05, 0)
            tr.update(arPosition: m.rotated(by: theta) + t0)
        }
        XCTAssertTrue(tr.isAligned)
        XCTAssertEqual(normalizeAngle(tr.theta! - theta), 0, accuracy: 2 * .pi / 180)
    }
}

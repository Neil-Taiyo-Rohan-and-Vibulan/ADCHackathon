import XCTest
@testable import TerpFinderCore

final class GeometryTests: XCTestCase {
    let eps = 1e-9

    func assertVec(_ a: Vec2, _ b: Vec2, _ tol: Double = 1e-9, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: tol, file: file, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: tol, file: file, line: line)
    }

    func testPixelToMapSignsAndInverse() {
        let s = FloorPlanScale(metersPerPixel: 0.05, originXPx: 50, originYPx: 500)
        assertVec(s.mapPoint(pixelX: 50, pixelY: 500), .zero)
        // Right in image = +X; up in image (smaller pixelY) = +Y.
        assertVec(s.mapPoint(pixelX: 150, pixelY: 400), Vec2(5, 5))
        assertVec(s.mapPoint(pixelX: 0, pixelY: 600), Vec2(-2.5, -5))
        let p = s.pixel(for: Vec2(3.2, -1.1))
        assertVec(s.mapPoint(pixelX: p.x, pixelY: p.y), Vec2(3.2, -1.1))
    }

    func testNormalizeAngle() {
        XCTAssertEqual(normalizeAngle(3 * .pi), .pi, accuracy: eps)
        XCTAssertEqual(normalizeAngle(-.pi), .pi, accuracy: eps)
        XCTAssertEqual(normalizeAngle(-3 * .pi / 2), .pi / 2, accuracy: eps)
    }

    func testRotationIsCounterClockwise() {
        assertVec(Vec2(1, 0).rotated(by: .pi / 2), Vec2(0, 1))
        assertVec(Vec2(0, 1).rotated(by: .pi / 2), Vec2(-1, 0))
    }

    func testTransformInverseRoundTrip() {
        let tf = RigidTransform2D(theta: 0.7, translation: Vec2(3, -4))
        let p = Vec2(12.5, -3.25)
        assertVec(tf.applyInverse(tf.apply(p)), p)
        assertVec(tf.inverse.apply(tf.apply(p)), p)
        XCTAssertEqual(tf.mapHeading(fromAR: tf.arHeading(fromMap: 1.0)), 1.0, accuracy: eps)
    }

    func testARHorizontalProjection() {
        // ARKit: camera looking down -Z with no rotation => forward (0,0,-1) => horizontal (0, +1) => heading +pi/2.
        XCTAssertEqual(ARProjection.horizontalHeading(forwardX: 0, forwardY: 0, forwardZ: -1)!, .pi / 2, accuracy: eps)
        // Looking along +X world => heading 0.
        XCTAssertEqual(ARProjection.horizontalHeading(forwardX: 1, forwardY: 0, forwardZ: 0)!, 0, accuracy: eps)
        // Pitched down 30 deg still accepted; nearly vertical rejected.
        XCTAssertNotNil(ARProjection.horizontalHeading(forwardX: cos(0.52), forwardY: -sin(0.52), forwardZ: 0))
        XCTAssertNil(ARProjection.horizontalHeading(forwardX: 0.1, forwardY: -0.99, forwardZ: 0))
        let w = ARProjection.world(fromHorizontal: ARProjection.horizontal(worldX: 2, worldZ: 5))
        XCTAssertEqual(w.x, 2); XCTAssertEqual(w.z, 5)
    }

    func testSingleCheckpointNinetyDegrees() throws {
        // User stands at map (10, 0) facing +Y (pi/2). AR sees them at (1, 2) facing heading pi (AR -X).
        let tf = try Alignment.singleCheckpoint(knownMapPosition: Vec2(10, 0), knownMapHeading: .pi / 2,
                                                observedARPosition: Vec2(1, 2), observedARHeading: .pi)
        XCTAssertEqual(tf.theta, .pi / 2, accuracy: eps)
        assertVec(tf.apply(Vec2(10, 0)), Vec2(1, 2))
        // Walking 5 m further along map +Y => AR -X.
        assertVec(tf.apply(Vec2(10, 5)), Vec2(-4, 2))
        // Map +X => AR +Y.
        assertVec(tf.apply(Vec2(11, 0)), Vec2(1, 3))
        XCTAssertEqual(tf.arHeading(fromMap: .pi / 2), .pi, accuracy: eps)
    }

    func testTwoCheckpointRecoversTransform() throws {
        let truth = RigidTransform2D(theta: -1.1, translation: Vec2(-7, 2.5))
        let a = AlignmentPair(map: Vec2(0, 0), ar: truth.apply(Vec2(0, 0)))
        let b = AlignmentPair(map: Vec2(12, 3), ar: truth.apply(Vec2(12, 3)))
        let r = try Alignment.twoCheckpoint(a, b)
        XCTAssertEqual(r.transform.theta, truth.theta, accuracy: 1e-9)
        assertVec(r.transform.translation, truth.translation)
        XCTAssertLessThan(r.rmsResidualMeters, 1e-9)
    }

    func testTwoCheckpointRejectsShortBaselineAndInconsistency() {
        let a = AlignmentPair(map: Vec2(0, 0), ar: Vec2(0, 0))
        XCTAssertThrowsError(try Alignment.twoCheckpoint(a, AlignmentPair(map: Vec2(1, 0), ar: Vec2(1, 0)))) {
            guard case AlignmentError.baselineTooShort = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try Alignment.twoCheckpoint(a, AlignmentPair(map: Vec2(10, 0), ar: Vec2(0, 13)))) {
            guard case AlignmentError.inconsistentDisplacement = $0 else { return XCTFail("\($0)") }
        }
    }

    func testLeastSquaresWithNoiseAndHeldOut() throws {
        let truth = RigidTransform2D(theta: 2.3, translation: Vec2(4, -9))
        let mapPts = [Vec2(0, 0), Vec2(20, 0), Vec2(20, 15), Vec2(0, 15), Vec2(10, 7)]
        let noise = [Vec2(0.05, -0.02), Vec2(-0.04, 0.03), Vec2(0.02, 0.05), Vec2(-0.03, -0.04), Vec2(0.01, 0)]
        let pairs = zip(mapPts, noise).map { AlignmentPair(map: $0, ar: truth.apply($0) + $1) }
        let r = try Alignment.leastSquares(Array(pairs.prefix(4)))
        XCTAssertEqual(r.transform.theta, truth.theta, accuracy: 0.01)
        XCTAssertLessThan(r.rmsResidualMeters, 0.1)
        let held = Alignment.errors(of: r.transform, on: [pairs[4]])
        XCTAssertLessThan(held[0], 0.15)
    }

    func testLeastSquaresRejectsDegenerateAndScaleMismatch() {
        let clustered = (0..<4).map { i in AlignmentPair(map: Vec2(Double(i) * 0.1, 0), ar: Vec2(Double(i) * 0.1, 0)) }
        XCTAssertThrowsError(try Alignment.leastSquares(clustered)) { XCTAssertEqual($0 as? AlignmentError, .degenerateConfiguration) }
        let scaled = [Vec2(0, 0), Vec2(10, 0), Vec2(0, 10)].map { AlignmentPair(map: $0, ar: $0 * 1.5) }
        XCTAssertThrowsError(try Alignment.leastSquares(scaled)) {
            guard case AlignmentError.scaleMismatch = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try Alignment.leastSquares([AlignmentPair(map: .zero, ar: .zero)]))
    }
}

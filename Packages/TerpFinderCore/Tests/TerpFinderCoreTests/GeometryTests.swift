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
}

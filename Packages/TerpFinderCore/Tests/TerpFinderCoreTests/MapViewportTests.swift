import XCTest
@testable import TerpFinderCore

final class MapViewportTests: XCTestCase {
    private func vp(rotation: Double = 0, zoom: Double = 10) -> MapViewport {
        MapViewport(center: Vec2(5, 7), zoom: zoom, rotation: rotation, screenWidth: 400, screenHeight: 800)
    }

    func testRoundTrip() {
        let v = vp(rotation: 0.7, zoom: 13)
        let p = Vec2(-3.2, 11.5)
        let s = v.screenPoint(for: p)
        let back = v.mapPoint(forScreenX: s.x, y: s.y)
        XCTAssertEqual(back.x, p.x, accuracy: 1e-9); XCTAssertEqual(back.y, p.y, accuracy: 1e-9)
    }

    func testCenterAtScreenCenter() {
        let s = vp(rotation: 1.1).screenPoint(for: Vec2(5, 7))
        XCTAssertEqual(s.x, 200, accuracy: 1e-9); XCTAssertEqual(s.y, 400, accuracy: 1e-9)
    }

    func testNorthUp() {
        let v = vp()
        let up = v.screenPoint(for: Vec2(5, 8)), right = v.screenPoint(for: Vec2(6, 7))
        XCTAssertEqual(up.x, 200, accuracy: 1e-9); XCTAssertLessThan(up.y, 400)
        XCTAssertGreaterThan(right.x, 200); XCTAssertEqual(right.y, 400, accuracy: 1e-9)
    }

    func testHeadingUp() {
        for h in [0.0, 1.0, -2.0, 3.0] {
            var v = vp()
            v.rotation = v.headingUpRotation(forMapHeading: h)
            let ahead = v.screenPoint(for: v.center + Vec2.unit(heading: h))
            XCTAssertEqual(ahead.x, 200, accuracy: 1e-9)
            XCTAssertEqual(ahead.y, 400 - 10, accuracy: 1e-9)
            XCTAssertEqual(v.markerScreenAngle(forMapHeading: h), 0, accuracy: 1e-9)
        }
    }

    func testMarkerAngleNorthUp() {
        let v = vp()
        XCTAssertEqual(v.markerScreenAngle(forMapHeading: .pi / 2), 0, accuracy: 1e-9)   // north: up
        XCTAssertEqual(v.markerScreenAngle(forMapHeading: 0), .pi / 2, accuracy: 1e-9)   // east: clockwise 90
    }

    func testZoomScaling() {
        let a = vp(zoom: 10).screenPoint(for: Vec2(6, 7)).x - 200
        let b = vp(zoom: 20).screenPoint(for: Vec2(6, 7)).x - 200
        XCTAssertEqual(b, 2 * a, accuracy: 1e-9)
        XCTAssertEqual(MapViewport.zoom(fittingMeters: 25, screenWidth: 400), 16, accuracy: 1e-9)
    }
}

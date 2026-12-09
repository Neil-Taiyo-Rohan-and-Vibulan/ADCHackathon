import XCTest
@testable import TerpFinderCore

final class StartScanTests: XCTestCase {
    // Field pointing north and 60 degrees down (typical mid-latitude), gravity straight down.
    func field(northTo n: (Double, Double, Double), down: (Double, Double, Double)) -> (x: Double, y: Double, z: Double) {
        let c = cos(60 * Double.pi / 180), s = sin(60 * Double.pi / 180)
        return (n.0 * c + down.0 * s, n.1 * c + down.1 * s, n.2 * c + down.2 * s)
    }

    func testFlatPhoneTopAxis() throws {
        // Flat, screen up: device z = up, gravity = -z. Top of phone (y) points north.
        let g = (x: 0.0, y: 0.0, z: -1.0)
        let m = field(northTo: (0, 1, 0), down: (0, 0, -1))
        XCTAssertEqual(try XCTUnwrap(CompassMath.heading(axis: (0, 1, 0), gravity: g, magnetic: m)), 0, accuracy: 1e-6)
        // Device x (right edge) then points east.
        XCTAssertEqual(try XCTUnwrap(CompassMath.heading(axis: (1, 0, 0), gravity: g, magnetic: m)), 90, accuracy: 1e-6)
        // Camera points straight down: no heading.
        XCTAssertNil(CompassMath.heading(axis: (0, 0, -1), gravity: g, magnetic: m))
    }

    func testUprightPhoneCameraAxis() throws {
        // Upright portrait: device y = up, gravity = -y, camera (-z) faces the wall. Camera faces east:
        // device -z = east, so device +x = south... north is device +x? Right-handed: x = y × z.
        // Let camera (-z) = east, y = up => z = west, x = y × z = up × west = south. So north = -x.
        let g = (x: 0.0, y: -1.0, z: 0.0)
        let m = field(northTo: (-1, 0, 0), down: (0, -1, 0))
        XCTAssertEqual(try XCTUnwrap(CompassMath.heading(axis: (0, 0, -1), gravity: g, magnetic: m)), 90, accuracy: 1e-6)
    }

    func testCompassFromSign() {
        // Facing map +Y (90 deg) while the compass reads 10: magnetic north is at map heading 100 deg.
        let c = CompassModel.fromSign(facingMapDegrees: 90, cameraCompassDegrees: 10)
        XCTAssertEqual(c.northMapHeading * 180 / .pi, 100, accuracy: 1e-9)
        XCTAssertEqual(c.mapHeading(compassDegrees: 10), .pi / 2, accuracy: 1e-9)
        XCTAssertEqual(c.difference(to: CompassModel(northMapHeading: 120 * .pi / 180)), 20 * .pi / 180, accuracy: 1e-9)
    }

    func testSignMatching() {
        var m = RoomSignMatcher(roomNumbers: ["6213", "6211", "6211A", "6101"])
        XCTAssertEqual(m.candidates(in: ["Room 6213"]), ["6213"])
        XCTAssertEqual(m.candidates(in: ["62130"]), [])               // whole tokens only
        XCTAssertEqual(m.candidates(in: ["6211 A"]), ["6211A"])
        XCTAssertNil(m.add(["6213"], at: 0))
        XCTAssertNil(m.add(["6213", "6101"], at: 0.3))                 // ambiguous read ignored
        XCTAssertEqual(m.add(["6213 D"], at: 0.6), "6213")
        m.reset()
        XCTAssertNil(m.add(["6213"], at: 10))
        XCTAssertNil(m.add(["6213"], at: 13))                          // outside the window
    }

    func testFloor6DraftValidatesAndAllRoomsReachable() throws {
        let jw = try XCTUnwrap(BuildingCatalog.bundled().first { $0.building.id == "jw" })
        XCTAssertEqual(jw.floors.map(\.floorNumber), [6])
        XCTAssertGreaterThanOrEqual(jw.publicRooms.count, 80)
        XCTAssertTrue(jw.rooms.allSatisfy { $0.signFacingDegrees != nil })
        let graph = NavigationGraph(dataset: jw, floorId: "jw-floor-6")
        let from = try XCTUnwrap(jw.publicRooms.first { $0.roomNumber == "6255" })
        for room in jw.publicRooms {
            XCTAssertNoThrow(try graph.shortestRoute(from: .node(from.doorwayNodeId), to: room.doorwayNodeId), room.roomNumber)
            XCTAssertNotNil(GraphTracker(graph: graph, startNodeId: room.doorwayNodeId, compass: CompassModel(northMapHeading: 1.76)), room.roomNumber)
        }
    }
}

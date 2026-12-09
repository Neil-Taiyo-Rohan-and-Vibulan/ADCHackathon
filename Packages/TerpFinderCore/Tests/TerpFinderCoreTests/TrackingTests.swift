import XCTest
@testable import TerpFinderCore

final class StepDetectorTests: XCTestCase {
    func testCountsWalkingStepsAndIgnoresJitter() {
        var d = StepDetector()
        var steps = 0
        for i in 0..<250 {   // 5 s at 50 Hz, 2 steps/s
            let t = Double(i) / 50
            if d.add(verticalAcceleration: 0.25 * sin(2 * .pi * 2 * t), time: t) { steps += 1 }
        }
        XCTAssertEqual(steps, 10, accuracy: 1)
        d.reset(); steps = 0
        for i in 0..<250 {
            let t = Double(i) / 50
            if d.add(verticalAcceleration: 0.03 * sin(2 * .pi * 7 * t), time: t) { steps += 1 }
        }
        XCTAssertEqual(steps, 0)
    }
}

final class TrackingTests: XCTestCase {
    // Synthetic floor: corridor (0,0)-(10,0)=S101-(20,0)=x1-(30,0)=S103-(40,0); north corridor x1-(20,10)=S110-(20,20)-(30,20)=S120.
    var graph: NavigationGraph!
    let north = CompassModel(northMapHeading: .pi / 2)   // compass 0 = map +Y, 90 = map +X (east)

    override func setUpWithError() throws {
        let ds = try DatasetCodec.syntheticFixture()
        graph = NavigationGraph(dataset: ds, floorId: ds.floors[0].id)
    }

    func testCompassConversion() {
        XCTAssertEqual(north.mapHeading(compassDegrees: 0), .pi / 2, accuracy: 1e-9)
        XCTAssertEqual(north.mapHeading(compassDegrees: 90), 0, accuracy: 1e-9)
        XCTAssertEqual(abs(north.mapHeading(compassDegrees: 270)), .pi, accuracy: 1e-9)
    }

    func testWalksAlongHallwayAndThroughJunctions() throws {
        var t = try XCTUnwrap(GraphTracker(graph: graph, startNodeId: "syn-n-s101", compass: north))
        for _ in 0..<20 { t.step(compassDegrees: 90, strideMeters: 0.7) }      // 14 m east
        XCTAssertEqual(t.position.x, 24, accuracy: 1e-6); XCTAssertEqual(t.position.y, 0, accuracy: 1e-6)
        for _ in 0..<10 { t.step(compassDegrees: 270, strideMeters: 0.7) }     // 7 m back west
        XCTAssertEqual(t.position.x, 17, accuracy: 1e-6)
    }

    func testCompassNoiseStaysOnHallway() throws {
        var t = try XCTUnwrap(GraphTracker(graph: graph, startNodeId: "syn-n-s101", compass: north))
        for i in 0..<10 { t.step(compassDegrees: 90 + (i % 2 == 0 ? 30 : -30), strideMeters: 0.7) }
        XCTAssertEqual(t.position.y, 0, accuracy: 1e-9)   // never leaves the corridor
        XCTAssertEqual(t.position.x, 17, accuracy: 1e-6)
    }

    func testTurningEarlySnapsToTheCorner() throws {
        // User actually walks 10 m to the junction, but strides are underestimated (0.5 m -> 7 m counted).
        var t = try XCTUnwrap(GraphTracker(graph: graph, startNodeId: "syn-n-s101", compass: north))
        for _ in 0..<14 { t.step(compassDegrees: 90, strideMeters: 0.5) }
        XCTAssertEqual(t.position.x, 17, accuracy: 1e-6)
        // They turn north at the real junction. One odd step could be sway, so the first is held;
        // the second confirms the turn: snap to x1 (3 m ahead) and continue north.
        XCTAssertEqual(t.step(compassDegrees: 0, strideMeters: 0.5), .blocked)
        XCTAssertEqual(t.step(compassDegrees: 0, strideMeters: 0.5), .turnedAtCorner(nodeId: "syn-n-x1"))
        XCTAssertEqual(t.position.x, 20, accuracy: 1e-6)
        XCTAssertEqual(t.position.y, 0.5, accuracy: 1e-6)
        XCTAssertEqual(t.strideScale, 1)   // 7 m is too short a stretch to learn the stride from
    }

    func testSideStepWithNoHallwayIsBlocked() throws {
        var t = try XCTUnwrap(GraphTracker(graph: graph, startNodeId: "syn-n-s101", compass: north))
        t.step(compassDegrees: 90, strideMeters: 1)   // (11,0): 9 m from the only junction with a north corridor
        XCTAssertEqual(t.step(compassDegrees: 0, strideMeters: 0.7), .blocked)
        XCTAssertEqual(t.step(compassDegrees: 0, strideMeters: 0.7), .blocked)
        XCTAssertEqual(t.position.x, 11, accuracy: 1e-6)
    }

    func testOvershootingACornerSnapsBackAndShortensStride() throws {
        // Strides over-counted: the tracker thinks the user is 3 m past the junction when they turn north.
        var t = try XCTUnwrap(GraphTracker(graph: graph, startNodeId: "syn-n-s101", compass: north))
        for _ in 0..<13 { t.step(compassDegrees: 90, strideMeters: 1) }
        XCTAssertEqual(t.position.x, 23, accuracy: 1e-6)
        t.step(compassDegrees: 0, strideMeters: 1)
        XCTAssertEqual(t.step(compassDegrees: 0, strideMeters: 1), .turnedAtCorner(nodeId: "syn-n-x1"))
        XCTAssertEqual(t.position.x, 20, accuracy: 1e-6)
        XCTAssertLessThan(t.strideScale, 1)
    }

    func testOneSwayStepDoesNotTurn() throws {
        var t = try XCTUnwrap(GraphTracker(graph: graph, startNodeId: "syn-n-s101", compass: north))
        for _ in 0..<8 { t.step(compassDegrees: 90, strideMeters: 1) }    // (18,0), 2 m before x1
        XCTAssertEqual(t.step(compassDegrees: 0, strideMeters: 1), .blocked)   // one odd reading
        XCTAssertEqual(t.step(compassDegrees: 90, strideMeters: 1), .moved)    // back on course
        XCTAssertEqual(t.position.x, 19, accuracy: 1e-6); XCTAssertEqual(t.position.y, 0, accuracy: 1e-6)
    }

    func testCompassBiasIsLearnedFromStraightWalking() throws {
        // Real compass reads 20 degrees high (building steel); model starts unaware.
        var t = try XCTUnwrap(GraphTracker(graph: graph, startNodeId: "syn-n-s101", compass: north))
        for _ in 0..<40 { t.step(compassDegrees: 90 + 20, strideMeters: 0.25) }
        XCTAssertEqual(t.compass.mapHeading(compassDegrees: 110), 0, accuracy: 2 * .pi / 180)
    }

    func testRouteFromTrackedPosition() throws {
        let ds = try DatasetCodec.syntheticFixture()
        var t = try XCTUnwrap(GraphTracker(graph: graph, startNodeId: "syn-n-s101", compass: north))
        for _ in 0..<10 { t.step(compassDegrees: 90, strideMeters: 0.5) }   // (15,0)
        let r = try NavigationPlanner.route(in: ds, from: t.routeStart, to: ds.room("syn-r-s120")!)
        XCTAssertEqual(r.distanceMeters, 35, accuracy: 1e-6)
        XCTAssertEqual(r.positions.first!.x, 15, accuracy: 1e-6)
    }
}

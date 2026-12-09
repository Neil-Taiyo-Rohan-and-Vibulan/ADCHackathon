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
        // They turn north at the real junction: the tracker snaps to x1 (3 m ahead) and continues north.
        XCTAssertEqual(t.step(compassDegrees: 0, strideMeters: 0.5), .turnedAtCorner(nodeId: "syn-n-x1"))
        XCTAssertEqual(t.position.x, 20, accuracy: 1e-6); XCTAssertEqual(t.position.y, 0.5, accuracy: 1e-6)
    }

    func testSideStepWithNoHallwayIsBlocked() throws {
        var t = try XCTUnwrap(GraphTracker(graph: graph, startNodeId: "syn-n-s101", compass: north))
        for _ in 0..<5 { t.step(compassDegrees: 90, strideMeters: 1) }   // (15,0): 5 m from any junction
        XCTAssertEqual(t.step(compassDegrees: 0, strideMeters: 0.7), .blocked)
        XCTAssertEqual(t.position.x, 15, accuracy: 1e-6)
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

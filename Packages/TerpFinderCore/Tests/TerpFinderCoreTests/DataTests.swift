import XCTest
@testable import TerpFinderCore

final class DataTests: XCTestCase {
    func testSyntheticFixtureLoadsValidatesAndRoutes() throws {
        let ds = try DatasetCodec.syntheticFixture()
        XCTAssertTrue(ds.isSynthetic)
        XCTAssertTrue(ds.building.name.contains("NOT A REAL BUILDING"))
        XCTAssertEqual(DatasetValidator.validate(ds), [])
        let g = NavigationGraph(dataset: ds, floorId: ds.floors[0].id)
        let r = try g.shortestRoute(from: .node("syn-n-s101"), to: "syn-n-s120")
        XCTAssertEqual(r.distanceMeters, 40, accuracy: 1e-6)
        XCTAssertEqual(r.maneuvers.map(\.kind), [.depart, .left, .right, .arrive])
    }

    func testCodecRoundTripAndChecksum() throws {
        let ds = try DatasetCodec.syntheticFixture()
        let data = try DatasetCodec.encoder().encode(ds)
        XCTAssertEqual(try DatasetCodec.decode(data), ds)
        let a = DatasetCodec.sha256Hex(data)
        XCTAssertEqual(a.count, 64)
        XCTAssertEqual(a, DatasetCodec.sha256Hex(data))
        XCTAssertEqual(DatasetCodec.sha256Hex(Data("abc".utf8)),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testValidatorCatchesProblems() throws {
        var ds = try DatasetCodec.syntheticFixture()
        ds.edges[0].weightMeters = 1            // shorter than straight-line 10 m
        ds.edges[1].toNodeId = "missing"
        ds.rooms[1].roomNumber = "s101"         // duplicate of S101 after normalization
        ds.floors[0].metersPerPixel = 0
        ds.nodes.append(NavigationNode(id: "up", floorId: "syn-floor-2", xMeters: 0, yMeters: 0, nodeType: .staircase))
        let codes = Set(DatasetValidator.validate(ds).map(\.code))
        XCTAssertTrue(codes.isSuperset(of: ["scale", "ref", "duplicate_room"]), "\(codes)")
    }

    func testCrossFloorEdgeMustBeConnector() throws {
        var ds = try DatasetCodec.syntheticFixture()
        var f2 = ds.floors[0]; f2.id = "f2"; f2.floorNumber = 2
        ds.floors.append(f2)
        ds.nodes.append(NavigationNode(id: "f2n", floorId: "f2", xMeters: 0, yMeters: 0, nodeType: .staircase))
        ds.edges.append(NavigationEdge(id: "bad", fromNodeId: "syn-n-entrance", toNodeId: "f2n", weightMeters: 8, edgeType: .hallway))
        XCTAssertTrue(DatasetValidator.validate(ds).contains { $0.code == "cross_floor" })
        ds.edges[ds.edges.count - 1].edgeType = .staircase
        XCTAssertFalse(DatasetValidator.validate(ds).contains { $0.code == "cross_floor" })
    }
}

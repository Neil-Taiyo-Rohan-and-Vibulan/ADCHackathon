import XCTest
@testable import TerpFinderCore

final class FloorPlanAssetsTests: XCTestCase {
    private func loadJW() throws -> BuildingDataset {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "johnson_whittle", withExtension: "json"))
        return try DatasetCodec.decode(Data(contentsOf: url))
    }

    private func pngSize(_ url: URL) throws -> (Int, Int) {
        let d = try Data(contentsOf: url)
        XCTAssertGreaterThanOrEqual(d.count, 24)
        XCTAssertEqual(Array(d[0..<8]), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        XCTAssertEqual(Array(d[12..<16]), Array("IHDR".utf8))
        func be(_ o: Int) -> Int { d[o..<o + 4].reduce(0) { $0 << 8 | Int($1) } }
        return (be(16), be(20))
    }

    func testImagesResolveAndMatchFloorSize() throws {
        let ds = try loadJW()
        XCTAssertEqual(ds.floors.map(\.floorNumber).sorted(), [5, 6])
        for floor in ds.floors {
            let url = try XCTUnwrap(FloorPlanAssets.imageURL(for: floor), floor.id)
            XCTAssertEqual(url.lastPathComponent, "jw_floor\(floor.floorNumber)_fm.png")
            let (w, h) = try pngSize(url)
            XCTAssertEqual(w, Int(floor.imageWidthPx), floor.id)
            XCTAssertEqual(h, Int(floor.imageHeightPx), floor.id)
        }
    }

    func testAllNodesInsideTheirFloorImage() throws {
        let ds = try loadJW()
        for floor in ds.floors {
            let nodes = ds.nodes.filter { $0.floorId == floor.id }
            XCTAssertFalse(nodes.isEmpty, floor.id)
            for n in nodes {
                let p = floor.scale.pixel(for: n.position)
                XCTAssertTrue(p.x >= 0 && p.x < Double(floor.imageWidthPx) && p.y >= 0 && p.y < Double(floor.imageHeightPx), "node \(n.id) outside image")
            }
        }
    }
}

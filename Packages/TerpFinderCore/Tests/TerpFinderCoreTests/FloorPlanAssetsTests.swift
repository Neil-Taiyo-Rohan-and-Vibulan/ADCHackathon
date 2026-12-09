import XCTest
@testable import TerpFinderCore

final class FloorPlanAssetsTests: XCTestCase {
    private func loadJW() throws -> BuildingDataset {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "johnson_whittle_floor6", withExtension: "json"))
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

    func testImageResolvesAndMatchesFloorSize() throws {
        let ds = try loadJW()
        let floor = try XCTUnwrap(ds.floors.first)
        let url = try XCTUnwrap(FloorPlanAssets.imageURL(for: floor))
        XCTAssertEqual(url.lastPathComponent, "jw_floor6_fm.png")
        let (w, h) = try pngSize(url)
        XCTAssertEqual(w, Int(floor.imageWidthPx))
        XCTAssertEqual(h, Int(floor.imageHeightPx))
    }

    func testAllNodesInsideImage() throws {
        let ds = try loadJW()
        let floor = try XCTUnwrap(ds.floors.first)
        for n in ds.nodes where n.floorId == floor.id {
            let p = floor.scale.pixel(for: n.position)
            XCTAssertTrue(p.x >= 0 && p.x < Double(floor.imageWidthPx) && p.y >= 0 && p.y < Double(floor.imageHeightPx), "node \(n.id) outside image")
        }
    }
}

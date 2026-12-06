import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

public enum DatasetCodec {
    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .iso8601
        return d
    }

    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    public static func decode(_ data: Data) throws -> BuildingDataset {
        try decoder().decode(BuildingDataset.self, from: data)
    }

    /// Clearly labeled synthetic development fixture (NOT real Physics Building data).
    public static func syntheticFixture() throws -> BuildingDataset {
        guard let url = Bundle.module.url(forResource: "synthetic_building", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try decode(Data(contentsOf: url))
    }

    #if canImport(CryptoKit)
    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    #endif
}

public struct ValidationIssue: Hashable, Sendable, CustomStringConvertible {
    public var code: String
    public var message: String
    public var description: String { "[\(code)] \(message)" }
}

/// Deterministic integrity checks. A release must have zero issues before publication.
public enum DatasetValidator {
    /// Allowed gap between an edge weight and the straight-line node distance (metres).
    public static let weightTolerance = 0.5

    public static func validate(_ ds: BuildingDataset) -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        func fail(_ code: String, _ msg: String) { issues.append(ValidationIssue(code: code, message: msg)) }

        if ds.schemaVersion != BuildingDataset.supportedSchemaVersion {
            fail("schema", "Unsupported schema_version \(ds.schemaVersion)")
        }
        if ds.release.buildingId != ds.building.id { fail("release", "Release building_id mismatch") }

        func checkUnique<T: Identifiable>(_ items: [T], _ name: String) where T.ID == EntityID {
            var seen = Set<EntityID>()
            for i in items {
                if i.id.isEmpty { fail("id", "\(name) has empty id") }
                if !seen.insert(i.id).inserted { fail("duplicate_id", "\(name) id \(i.id) duplicated") }
            }
        }
        checkUnique(ds.floors, "floor"); checkUnique(ds.nodes, "node"); checkUnique(ds.edges, "edge")
        checkUnique(ds.rooms, "room"); checkUnique(ds.checkpoints, "checkpoint")
        checkUnique(ds.localizationZones, "zone"); checkUnique(ds.spatialMaps, "spatial_map")
        checkUnique(ds.referenceImages, "reference_image")

        let floors = Dictionary(ds.floors.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let nodes = Dictionary(ds.nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let rooms = Dictionary(ds.rooms.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let zones = Dictionary(ds.localizationZones.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        for f in ds.floors {
            if f.buildingId != ds.building.id { fail("floor", "Floor \(f.id) belongs to another building") }
            if !(f.metersPerPixel.isFinite && f.metersPerPixel > 0) { fail("scale", "Floor \(f.id) meters_per_pixel invalid") }
            if f.imageWidthPx <= 0 || f.imageHeightPx <= 0 { fail("image", "Floor \(f.id) image size invalid") }
            if !(f.originXPx.isFinite && f.originYPx.isFinite) { fail("origin", "Floor \(f.id) origin invalid") }
        }
        for n in ds.nodes {
            if floors[n.floorId] == nil { fail("ref", "Node \(n.id) unknown floor \(n.floorId)") }
            if !n.position.isFinite { fail("coord", "Node \(n.id) non-finite position") }
        }
        for e in ds.edges {
            guard let a = nodes[e.fromNodeId], let b = nodes[e.toNodeId] else {
                fail("ref", "Edge \(e.id) references unknown node"); continue
            }
            if e.fromNodeId == e.toNodeId { fail("edge", "Edge \(e.id) is a self-loop") }
            if !(e.weightMeters.isFinite && e.weightMeters > 0) { fail("weight", "Edge \(e.id) weight must be positive and finite") }
            if a.floorId != b.floorId {
                if !(e.edgeType == .staircase || e.edgeType == .elevator) {
                    fail("cross_floor", "Edge \(e.id) crosses floors but is not a staircase/elevator connector")
                }
            } else if e.weightMeters.isFinite && e.weightMeters + weightTolerance < a.position.distance(to: b.position) {
                fail("scale", "Edge \(e.id) weight \(e.weightMeters) shorter than straight-line distance")
            }
        }
        var labels = Set<String>()
        for r in ds.rooms {
            if floors[r.floorId] == nil { fail("ref", "Room \(r.id) unknown floor") }
            if r.roomNumber.trimmingCharacters(in: .whitespaces).isEmpty { fail("room", "Room \(r.id) empty room_number") }
            if !labels.insert("\(r.floorId)|\(SignText.normalize(r.roomNumber))").inserted {
                fail("duplicate_room", "Room number \(r.roomNumber) duplicated on floor \(r.floorId)")
            }
            if let n = nodes[r.doorwayNodeId] {
                if n.floorId != r.floorId { fail("floor_mismatch", "Room \(r.id) doorway on another floor") }
            } else { fail("ref", "Room \(r.id) unknown doorway node") }
        }
        for c in ds.checkpoints {
            if let n = nodes[c.nodeId] {
                if n.floorId != c.floorId { fail("floor_mismatch", "Checkpoint \(c.id) node on another floor") }
            } else { fail("ref", "Checkpoint \(c.id) unknown node") }
            if let rid = c.roomId {
                if let r = rooms[rid] { if r.floorId != c.floorId { fail("floor_mismatch", "Checkpoint \(c.id) room on another floor") } }
                else { fail("ref", "Checkpoint \(c.id) unknown room") }
            }
            if c.normalizedSignText != SignText.normalize(c.signText) || c.normalizedSignText.isEmpty {
                fail("sign", "Checkpoint \(c.id) normalized_sign_text does not match normalize(sign_text)")
            }
            if !(c.scanPosition.isFinite && c.expectedHeadingRadians.isFinite) { fail("coord", "Checkpoint \(c.id) non-finite pose") }
            if !(c.recommendedScanDistanceMeters > 0 && c.recommendedScanDistanceMeters < 10) {
                fail("scan_distance", "Checkpoint \(c.id) implausible scan distance")
            }
        }
        for z in ds.localizationZones {
            if floors[z.floorId] == nil { fail("ref", "Zone \(z.id) unknown floor") }
            if z.boundaryPolygon.count < 3 || !z.boundaryPolygon.allSatisfy(\.isFinite) {
                fail("zone", "Zone \(z.id) needs >=3 finite polygon vertices")
            }
        }
        let hex = Set("0123456789abcdef")
        for m in ds.spatialMaps {
            if zones[m.zoneId] == nil { fail("ref", "Spatial map \(m.id) unknown zone") }
            if m.sha256Checksum.count != 64 || !m.sha256Checksum.allSatisfy({ hex.contains($0) }) {
                fail("checksum", "Spatial map \(m.id) sha256 must be 64 lowercase hex chars")
            }
            if m.fileSizeBytes <= 0 { fail("spatial_map", "Spatial map \(m.id) file size invalid") }
        }
        for img in ds.referenceImages where zones[img.zoneId] == nil {
            fail("ref", "Reference image \(img.id) unknown zone")
        }
        return issues
    }
}

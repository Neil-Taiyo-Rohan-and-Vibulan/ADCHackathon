import Foundation

// Shared data contract. Mirrors docs/DATA_FORMAT.md.
// JSON keys are snake_case; decode with `DatasetCodec` (convertFromSnakeCase).
// IDs are strings (UUID strings in Supabase; readable IDs allowed in synthetic fixtures).
// Coordinates: floor-plan metres, X right, Y up, heading radians CCW from +X.

public typealias EntityID = String

public enum NodeType: String, Codable, Sendable, CaseIterable {
    case hallway, intersection, corner, doorway, entrance, staircase, elevator
}

public enum EdgeType: String, Codable, Sendable, CaseIterable {
    case hallway, doorway, staircase, elevator, ramp
}

public enum AccessibilityStatus: String, Codable, Sendable {
    case verifiedAccessible = "verified_accessible"
    case inaccessible
    case unknown
}

public struct Building: Codable, Hashable, Sendable, Identifiable {
    public var id: EntityID
    public var campusCode: String
    public var name: String
    public var address: String?
    public var latitude: Double?
    public var longitude: Double?

    public init(id: EntityID, campusCode: String, name: String, address: String? = nil,
                latitude: Double? = nil, longitude: Double? = nil) {
        self.id = id; self.campusCode = campusCode; self.name = name
        self.address = address; self.latitude = latitude; self.longitude = longitude
    }
}

public struct Floor: Codable, Hashable, Sendable, Identifiable {
    public var id: EntityID
    public var buildingId: EntityID
    public var floorNumber: Int
    public var displayName: String
    public var floorPlanPath: String
    public var imageWidthPx: Int
    public var imageHeightPx: Int
    public var metersPerPixel: Double
    public var originXPx: Double
    public var originYPx: Double
    /// Map heading (degrees CCW from +X) of magnetic north, if measured. Nil = assume north-up plan.
    public var magneticNorthMapHeadingDegrees: Double?

    public var scale: FloorPlanScale {
        FloorPlanScale(metersPerPixel: metersPerPixel, originXPx: originXPx, originYPx: originYPx)
    }
}

public struct NavigationNode: Codable, Hashable, Sendable, Identifiable {
    public var id: EntityID
    public var floorId: EntityID
    public var xMeters: Double
    public var yMeters: Double
    public var nodeType: NodeType

    public init(id: EntityID, floorId: EntityID, xMeters: Double, yMeters: Double, nodeType: NodeType) {
        self.id = id; self.floorId = floorId; self.xMeters = xMeters; self.yMeters = yMeters; self.nodeType = nodeType
    }

    public var position: Vec2 { Vec2(xMeters, yMeters) }
}

public struct NavigationEdge: Codable, Hashable, Sendable, Identifiable {
    public var id: EntityID
    public var fromNodeId: EntityID
    public var toNodeId: EntityID
    public var weightMeters: Double
    public var edgeType: EdgeType
    public var bidirectional: Bool
    public var accessibilityStatus: AccessibilityStatus
    public var isActive: Bool

    public init(id: EntityID, fromNodeId: EntityID, toNodeId: EntityID, weightMeters: Double,
                edgeType: EdgeType = .hallway, bidirectional: Bool = true,
                accessibilityStatus: AccessibilityStatus = .unknown, isActive: Bool = true) {
        self.id = id; self.fromNodeId = fromNodeId; self.toNodeId = toNodeId
        self.weightMeters = weightMeters; self.edgeType = edgeType; self.bidirectional = bidirectional
        self.accessibilityStatus = accessibilityStatus; self.isActive = isActive
    }
}

public struct Room: Codable, Hashable, Sendable, Identifiable {
    public var id: EntityID
    public var floorId: EntityID
    /// Always a string: preserves leading zeros and alphanumerics (e.g. "0105", "1201A").
    public var roomNumber: String
    public var displayName: String
    public var doorwayNodeId: EntityID
    public var isPublic: Bool
    /// Map heading (degrees CCW from +X) you face when reading this room's door sign from the hallway.
    /// Used to set the compass when the start sign is scanned. Optional.
    public var signFacingDegrees: Double?
}

public enum PublicationStatus: String, Codable, Sendable {
    case draft, validated, published, retired
}

public struct BuildingRelease: Codable, Hashable, Sendable, Identifiable {
    public var id: EntityID
    public var buildingId: EntityID
    public var version: Int
    public var manifestPath: String
    public var checksum: String?
    public var publicationStatus: PublicationStatus
    public var createdAt: Date
    public var publishedAt: Date?
}

/// One immutable, self-consistent snapshot of a building. The app only ever routes on a
/// whole dataset, so graph/map/transform versions cannot mix.
public struct BuildingDataset: Codable, Hashable, Sendable {
    public static let supportedSchemaVersion = 1

    public var schemaVersion: Int
    /// True for development fixtures. UI must label synthetic data clearly.
    public var isSynthetic: Bool
    /// Optional warning shown in the UI (e.g. "DRAFT: unverified positions").
    public var notice: String?
    public var release: BuildingRelease
    public var building: Building
    public var floors: [Floor]
    public var nodes: [NavigationNode]
    public var edges: [NavigationEdge]
    public var rooms: [Room]
}

// MARK: - Runtime (not persisted in releases)

public enum ManeuverKind: String, Codable, Sendable {
    case depart, straight, slightLeft, left, slightRight, right, uTurn, arrive
}

public struct Maneuver: Codable, Hashable, Sendable {
    public var kind: ManeuverKind
    public var nodeId: EntityID
    public var distanceFromStartMeters: Double
}

public struct NavigationRoute: Codable, Hashable, Sendable {
    /// Ordered node IDs. May begin with `RouteStart.virtualNodeID` for a mid-edge start.
    public var nodeIds: [EntityID]
    public var edgeIds: [EntityID]
    /// Polyline positions, same order as nodeIds (map metres).
    public var positions: [Vec2]
    public var distanceMeters: Double
    public var maneuvers: [Maneuver]
}

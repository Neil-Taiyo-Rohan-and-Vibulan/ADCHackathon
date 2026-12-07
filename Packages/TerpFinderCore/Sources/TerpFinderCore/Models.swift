import Foundation

// Shared data contract. Mirrors supabase/migrations and docs/DATA_FORMAT.md.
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
}

public struct Checkpoint: Codable, Hashable, Sendable, Identifiable {
    public var id: EntityID
    public var floorId: EntityID
    public var roomId: EntityID?
    public var nodeId: EntityID
    public var signText: String
    public var normalizedSignText: String
    /// Where the user stands to scan (NOT the sign's wall position).
    public var scanXMeters: Double
    public var scanYMeters: Double
    /// Direction the user faces while scanning, map frame.
    public var expectedHeadingRadians: Double
    public var recommendedScanDistanceMeters: Double
    /// Where the sign itself is (on the wall). Optional; defaults to scan position + facing * scan distance.
    public var signXMeters: Double?
    public var signYMeters: Double?
    public var isActive: Bool

    public var scanPosition: Vec2 { Vec2(scanXMeters, scanYMeters) }
    public var signPosition: Vec2 {
        if let x = signXMeters, let y = signYMeters { return Vec2(x, y) }
        return scanPosition + Vec2.unit(heading: expectedHeadingRadians) * recommendedScanDistanceMeters
    }
    /// Direction the sign's wall faces (out of the wall, into the corridor), map frame.
    public var wallNormalHeading: Double { normalizeAngle(expectedHeadingRadians + .pi) }
}

public struct LocalizationZone: Codable, Hashable, Sendable, Identifiable {
    public var id: EntityID
    public var floorId: EntityID
    public var name: String
    public var boundaryPolygon: [Vec2]
    public var isActive: Bool
}

public struct SpatialMapMetadata: Codable, Hashable, Sendable, Identifiable {
    public var id: EntityID
    public var zoneId: EntityID
    public var mapVersion: Int
    public var filePath: String
    public var fileSizeBytes: Int
    public var sha256Checksum: String
    /// Transform direction: arPoint = R(theta) * mapPoint + t (see RigidTransform2D).
    public var alignmentRotationRadians: Double
    public var alignmentTranslationX: Double
    public var alignmentTranslationY: Double
    public var floorHeightInArSpace: Double?
    public var alignmentErrorMeters: Double?
    public var capturedAt: Date
    public var isActive: Bool

    public var alignment: RigidTransform2D {
        RigidTransform2D(theta: alignmentRotationRadians,
                         translation: Vec2(alignmentTranslationX, alignmentTranslationY))
    }
}

public struct ReferenceImage: Codable, Hashable, Sendable, Identifiable {
    public var id: EntityID
    public var zoneId: EntityID
    public var spatialMapId: EntityID?
    public var checkpointId: EntityID?
    public var imagePath: String
    public var captureXMeters: Double
    public var captureYMeters: Double
    public var captureHeadingRadians: Double
    public var featurePrintRevision: Int?
    public var capturedAt: Date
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
    public var checkpoints: [Checkpoint]
    public var localizationZones: [LocalizationZone]
    public var spatialMaps: [SpatialMapMetadata]
    public var referenceImages: [ReferenceImage]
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

public struct UserPose: Codable, Hashable, Sendable {
    public var position: Vec2
    public var headingRadians: Double?
    public var timestamp: Date
}

public enum LocalizationSource: String, Codable, Sendable {
    case spatialMap, checkpointOCR, twoCheckpoint, manual, continuous
}

public enum LocalizationQuality: String, Codable, Sendable {
    case unlocalized, approximate, calibrated, degraded, lost
}

public struct LocalizationEstimate: Codable, Hashable, Sendable {
    public var buildingId: EntityID
    public var floorId: EntityID
    public var position: Vec2?
    public var headingRadians: Double?
    public var timestamp: Date
    public var source: LocalizationSource
    public var quality: LocalizationQuality
    /// Only set when there is a defensible measurement (e.g. alignment RMS). Never invented.
    public var uncertaintyMeters: Double?
    /// AR session identifier this estimate is valid for; stale after a session reset.
    public var arSessionId: UUID?

    /// World-anchored arrows require a calibrated transform in the live AR session.
    public var allowsWorldArrows: Bool {
        quality == .calibrated && arSessionId != nil && headingRadians != nil
    }
}

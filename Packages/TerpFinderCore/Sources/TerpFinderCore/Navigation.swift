import Foundation

/// Bundled datasets (synthetic fixture + any local drafts) shipped inside the package.
public enum BuildingCatalog {
    /// All bundled datasets that decode and validate, sorted by building name.
    public static func bundled() -> [BuildingDataset] {
        let urls = Bundle.module.urls(forResourcesWithExtension: "json", subdirectory: nil) ?? []
        return urls.compactMap { try? DatasetCodec.decode(Data(contentsOf: $0)) }
            .filter { DatasetValidator.validate($0).isEmpty }
            .sorted { $0.building.name < $1.building.name }
    }
}

public extension BuildingDataset {
    /// Public destinations, sorted by room number (string order keeps leading zeros intact).
    var publicRooms: [Room] {
        rooms.filter(\.isPublic).sorted { $0.roomNumber.localizedStandardCompare($1.roomNumber) == .orderedAscending }
    }

    func activeCheckpoints(floorId: EntityID) -> [Checkpoint] {
        checkpoints.filter { $0.isActive && $0.floorId == floorId }
    }

    func room(_ id: EntityID) -> Room? { rooms.first { $0.id == id } }
}

/// Map <-> AR calibration valid only inside the AR session it was computed in.
public struct Calibration: Hashable, Sendable {
    public var transform: RigidTransform2D
    public var checkpointId: EntityID
    public var arSessionId: UUID
    public var timestamp: Date

    /// User confirmed they stand at `checkpoint`'s scan pose facing the sign. `cameraARPosition` and
    /// `cameraARHeading` are the horizontal camera pose captured at confirmation time.
    public static func fromCheckpoint(_ checkpoint: Checkpoint, cameraARPosition: Vec2, cameraARHeading: Double,
                                      arSessionId: UUID, at time: Date = Date()) throws -> Calibration {
        let tf = try Alignment.singleCheckpoint(knownMapPosition: checkpoint.scanPosition,
                                                knownMapHeading: checkpoint.expectedHeadingRadians,
                                                observedARPosition: cameraARPosition,
                                                observedARHeading: cameraARHeading)
        return Calibration(transform: tf, checkpointId: checkpoint.id, arSessionId: arSessionId, timestamp: time)
    }

    public func isValid(for sessionId: UUID) -> Bool { sessionId == arSessionId }
}

public enum NavigationPlanner {
    /// Same-floor route from a confirmed checkpoint to a destination room's doorway.
    public static func route(in dataset: BuildingDataset, from checkpoint: Checkpoint, to room: Room,
                             policy: RoutingPolicy = .init()) throws -> NavigationRoute {
        guard checkpoint.floorId == room.floorId else { throw RoutingError.unreachable }
        let graph = NavigationGraph(dataset: dataset, floorId: room.floorId, policy: policy)
        return try graph.shortestRoute(from: .node(checkpoint.nodeId), to: room.doorwayNodeId)
    }
}

/// An arrow to draw, in map coordinates.
public struct ArrowPlacement: Hashable, Sendable {
    public var position: Vec2
    public var headingRadians: Double
}

public enum ArrowLayout {
    /// Arrows along the route ahead of `alongMeters`: first one `leadMeters` ahead, then every
    /// `spacingMeters`, up to `lookaheadMeters`. Arrows within `cornerClearanceMeters` before a turn are
    /// skipped so they don't appear to cut through walls; the next arrow follows the new direction.
    public static func arrows(route: NavigationRoute, alongMeters: Double,
                              leadMeters: Double = 1.5, spacingMeters: Double = 2.5,
                              lookaheadMeters: Double = 15, cornerClearanceMeters: Double = 1.0) -> [ArrowPlacement] {
        let pts = route.positions
        guard pts.count >= 2 else { return [] }
        var cum = [0.0]
        for i in 1..<pts.count { cum.append(cum[i - 1] + pts[i].distance(to: pts[i - 1])) }
        let total = cum.last!
        let turnNodes = Set(route.maneuvers.filter { ![.depart, .arrive, .straight].contains($0.kind) }.map(\.nodeId))
        var out: [ArrowPlacement] = []
        var s = alongMeters + leadMeters
        let end = min(total, alongMeters + lookaheadMeters)
        while s < end - 1e-6 {
            guard let i = (0..<(pts.count - 1)).first(where: { s <= cum[$0 + 1] + 1e-9 }) else { break }
            let a = pts[i], b = pts[i + 1], seg = cum[i + 1] - cum[i]
            let nearTurn = i + 1 < pts.count - 1 && turnNodes.contains(route.nodeIds[i + 1])
                && cum[i + 1] - s < cornerClearanceMeters
            if seg > 1e-9 && !nearTurn {
                out.append(ArrowPlacement(position: a + (b - a) * ((s - cum[i]) / seg), headingRadians: (b - a).heading))
            }
            s += spacingMeters
        }
        return out
    }
}

public enum ArrivalPolicy {
    /// Arrived when little route remains and the user is near the route line (not on the other side of a wall).
    public static func hasArrived(_ p: RouteProgress, thresholdMeters: Double = 2.0, maxCrossTrackMeters: Double = 2.5) -> Bool {
        p.remainingMeters <= thresholdMeters && p.crossTrackMeters <= maxCrossTrackMeters
    }
}

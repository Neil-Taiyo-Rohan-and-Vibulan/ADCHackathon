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

// MARK: - Wall-based calibration, walk refinement, Find My-style guidance

public extension Calibration {
    /// Calibrate from the sign's wall as measured by ARKit (vertical plane at the sign).
    /// Independent of how the user stands: rotation = measured wall normal vs. the plan's wall normal,
    /// translation = measured sign position vs. the plan's sign position.
    static func fromWall(_ checkpoint: Checkpoint, signARPosition: Vec2, wallNormalARHeading: Double,
                         arSessionId: UUID, at time: Date = Date()) throws -> Calibration {
        guard signARPosition.isFinite, wallNormalARHeading.isFinite else { throw AlignmentError.nonFiniteInput }
        let theta = normalizeAngle(wallNormalARHeading - checkpoint.wallNormalHeading)
        let t = signARPosition - checkpoint.signPosition.rotated(by: theta)
        return Calibration(transform: RigidTransform2D(theta: theta, translation: t), checkpointId: checkpoint.id,
                           arSessionId: arSessionId, timestamp: time)
    }

    /// Two signs seen in the same AR session: rotation from the walked displacement (most robust).
    static func fromTwoSigns(first: (Checkpoint, Vec2), second: (Checkpoint, Vec2), arSessionId: UUID,
                             at time: Date = Date()) throws -> Calibration {
        let r = try Alignment.twoCheckpoint(AlignmentPair(map: first.0.signPosition, ar: first.1),
                                            AlignmentPair(map: second.0.signPosition, ar: second.1),
                                            maxDistanceMismatchMeters: 3, maxDistanceMismatchFraction: 0.35)
        return Calibration(transform: r.transform, checkpointId: second.0.id, arSessionId: arSessionId, timestamp: time)
    }

    /// Walk-to-align: the user walked from `arStart` to `arEnd` along a corridor whose plan direction is
    /// `mapDirection`. Re-rotates the map about `pivotMap` so the walk lines up with the corridor.
    /// Returns nil if the walk is too short or disagrees with the corridor by more than `maxCorrection`.
    func refinedByWalk(arStart: Vec2, arEnd: Vec2, mapDirection: Double, pivotMap: Vec2,
                       minDistance: Double = 3, maxCorrection: Double = .pi / 3) -> Calibration? {
        let d = arEnd - arStart
        guard d.length >= minDistance else { return nil }
        let correction = normalizeAngle(mapDirection - transform.mapHeading(fromAR: d.heading))
        guard abs(correction) <= maxCorrection else { return nil }
        let newTheta = normalizeAngle(d.heading - mapDirection)
        let pivotAR = transform.apply(pivotMap)
        var out = self
        out.transform = RigidTransform2D(theta: newTheta, translation: pivotAR - pivotMap.rotated(by: newTheta))
        return out
    }
}

public extension ARProjection {
    /// Which way the user is pointing the phone, on the horizontal plane, for any hold: upright (camera
    /// forward) or flat (top of the phone forward). Sums both horizontal projections; nil if neither has one.
    /// `forward` = camera -Z in world, `screenUp` = portrait screen-up axis in world.
    static func pointingHeading(forward f: (x: Double, y: Double, z: Double),
                                screenUp u: (x: Double, y: Double, z: Double)) -> Double? {
        let h = horizontal(worldX: f.x, worldZ: f.z) + horizontal(worldX: u.x, worldZ: u.z)
        guard h.length > 0.2 else { return nil }
        return h.heading
    }
}

public struct Guidance: Hashable, Sendable {
    /// Map point the arrow points at (a few metres ahead, or the next corner).
    public var target: Vec2
    /// Angle to turn, radians: positive = target is to the LEFT (CCW), negative = right.
    public var relativeBearing: Double
    public var distanceToTarget: Double

    public var isFacingTarget: Bool { abs(relativeBearing) < 20 * .pi / 180 }

    /// Target = next route vertex if it is within `lookaheadMeters`, else the point `lookaheadMeters` ahead.
    public static func compute(route: NavigationRoute, progress: RouteProgress, userMapPosition: Vec2,
                               userMapHeading: Double, lookaheadMeters: Double = 5) -> Guidance? {
        let pts = route.positions
        guard pts.count >= 2 else { return nil }
        var cum = [0.0]
        for i in 1..<pts.count { cum.append(cum[i - 1] + pts[i].distance(to: pts[i - 1])) }
        let last = pts.count - 1
        let k = min(max(progress.segmentIndex, 0), last - 1)
        let s = progress.alongRouteMeters
        func point(onSegment j: Int, at along: Double) -> Vec2 {
            let len = cum[j + 1] - cum[j]
            guard len > 1e-9 else { return pts[j + 1] }
            return pts[j] + (pts[j + 1] - pts[j]) * (min(max(along, cum[j]), cum[j + 1]) - cum[j]) / len
        }
        let toVertex = cum[k + 1] - s
        let target: Vec2
        if toVertex < 1.0 && k + 1 < last {
            // At a corner: point down the next corridor.
            target = point(onSegment: k + 1, at: cum[k + 1] + lookaheadMeters)
        } else if toVertex <= lookaheadMeters {
            // Approaching a corner or the destination: aim at it, never past it (no through-wall pointing).
            target = pts[k + 1]
        } else {
            target = point(onSegment: k, at: s + lookaheadMeters)
        }
        let v = target - userMapPosition
        guard v.length > 1e-6 else { return Guidance(target: target, relativeBearing: 0, distanceToTarget: 0) }
        return Guidance(target: target, relativeBearing: normalizeAngle(v.heading - userMapHeading), distanceToTarget: v.length)
    }
}

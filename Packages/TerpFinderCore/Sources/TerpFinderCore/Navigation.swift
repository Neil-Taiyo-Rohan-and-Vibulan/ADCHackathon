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
    /// Map-to-true-metres factor learned while walking (plans are often not to scale). 1 = trust the map.
    public var scale: Double = 1

    /// Map metres -> AR horizontal. Always use these (not `transform` directly) so `scale` is applied.
    public func toAR(_ map: Vec2) -> Vec2 { transform.apply(map * scale) }
    /// AR horizontal -> map metres.
    public func toMap(_ ar: Vec2) -> Vec2 { transform.applyInverse(ar) / scale }

    public static let scaleRange = 0.6...1.6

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
    /// `scale`: pass the previous calibration's learned scale when re-checking, so it isn't lost.
    static func fromWall(_ checkpoint: Checkpoint, signARPosition: Vec2, wallNormalARHeading: Double,
                         arSessionId: UUID, scale: Double = 1, at time: Date = Date()) throws -> Calibration {
        guard signARPosition.isFinite, wallNormalARHeading.isFinite else { throw AlignmentError.nonFiniteInput }
        let theta = normalizeAngle(wallNormalARHeading - checkpoint.wallNormalHeading)
        let t = signARPosition - (checkpoint.signPosition * scale).rotated(by: theta)
        return Calibration(transform: RigidTransform2D(theta: theta, translation: t), checkpointId: checkpoint.id,
                           arSessionId: arSessionId, timestamp: time, scale: scale)
    }

    /// Two signs seen in the same AR session: rotation from the walked displacement (most robust).
    static func fromTwoSigns(first: (Checkpoint, Vec2), second: (Checkpoint, Vec2), arSessionId: UUID,
                             at time: Date = Date()) throws -> Calibration {
        // Learn the plan's true scale from the walked distance between the two signs.
        let mapDist = first.0.signPosition.distance(to: second.0.signPosition)
        let arDist = first.1.distance(to: second.1)
        guard mapDist >= 3 else { throw AlignmentError.baselineTooShort(meters: mapDist) }
        let scale = min(max(arDist / mapDist, scaleRange.lowerBound), scaleRange.upperBound)
        let r = try Alignment.twoCheckpoint(AlignmentPair(map: first.0.signPosition * scale, ar: first.1),
                                            AlignmentPair(map: second.0.signPosition * scale, ar: second.1),
                                            maxDistanceMismatchMeters: 1.5, maxDistanceMismatchFraction: 0.2)
        return Calibration(transform: r.transform, checkpointId: second.0.id, arSessionId: arSessionId,
                           timestamp: time, scale: scale)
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
        let pivotAR = toAR(pivotMap)
        var out = self
        out.transform = RigidTransform2D(theta: newTheta, translation: pivotAR - (pivotMap * scale).rotated(by: newTheta))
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


// MARK: - Turn detection, snapping and route checkpoints

/// A turn the user actually made, detected from AR positions alone.
public struct TurnEvent: Hashable, Sendable {
    public var arPoint: Vec2
    public var arHeadingBefore: Double
    public var arHeadingAfter: Double
    /// Signed turn angle, radians: positive = left (CCW).
    public var angle: Double { normalizeAngle(arHeadingAfter - arHeadingBefore) }
}

/// Detects real turns from the walked AR path: a straight stretch (>= `beforeMeters`) followed by a
/// straight stretch (>= `afterMeters`) in a direction differing by more than `minAngle`.
public struct TurnDetector: Sendable {
    public var beforeMeters = 3.0, afterMeters = 2.0, minAngle = 50 * Double.pi / 180, straightness = 0.85
    private var pts: [Vec2] = []
    private var path: [Double] = []

    public init() {}
    public mutating func reset() { pts.removeAll(); path.removeAll() }

    public mutating func add(_ p: Vec2) -> TurnEvent? {
        if let last = pts.last {
            let d = last.distance(to: p)
            guard d >= 0.25 else { return nil }
            pts.append(p); path.append(path.last! + d)
        } else { pts.append(p); path.append(0); return nil }
        let total = path.last!
        // Candidate corner: the sample ~afterMeters back along the path.
        guard let k = path.lastIndex(where: { total - $0 >= afterMeters }),
              let j = path.lastIndex(where: { path[k] - $0 >= beforeMeters }) else { return nil }
        let before = pts[k] - pts[j], after = p - pts[k]
        guard before.length / (path[k] - path[j]) >= straightness, after.length / (total - path[k]) >= straightness else { return nil }
        let ev = TurnEvent(arPoint: pts[k], arHeadingBefore: before.heading, arHeadingAfter: after.heading)
        guard abs(ev.angle) >= minAngle else {
            // Keep the buffer bounded: drop history older than needed.
            if j > 0 { pts.removeFirst(j); path.removeFirst(j) }
            return nil
        }
        pts.removeFirst(k); path.removeFirst(k)   // start fresh from the corner (no double counting)
        return ev
    }
}

public extension Calibration {
    /// Route vertex index the user just turned at, if the detected turn plausibly matches one.
    /// Requires same turn direction and the vertex within `window` of the current along-route estimate.
    func matchTurn(_ ev: TurnEvent, route: NavigationRoute, alongMeters: Double,
                   windowBehind: Double = 6, windowAhead: Double = 15) -> Int? {
        let pts = route.positions
        guard pts.count >= 3 else { return nil }
        var cum = [0.0]
        for i in 1..<pts.count { cum.append(cum[i - 1] + pts[i].distance(to: pts[i - 1])) }
        let evMap = toMap(ev.arPoint)
        var best: (i: Int, d: Double)?
        for i in 1..<(pts.count - 1) {
            let a = pts[i] - pts[i - 1], b = pts[i + 1] - pts[i]
            let turn = atan2(a.cross(b), a.dot(b))
            guard abs(turn) >= 35 * .pi / 180, (turn > 0) == (ev.angle > 0) else { continue }
            guard cum[i] >= alongMeters - windowBehind, cum[i] <= alongMeters + windowAhead else { continue }
            let d = evMap.distance(to: pts[i])
            guard d <= windowAhead else { continue }
            if best == nil || d < best!.d { best = (i, d) }
        }
        return best?.i
    }

    /// Re-anchor at a confirmed turn: the corner's AR position becomes the route vertex; rotation is
    /// nudged so the walked direction matches the next corridor (if within `maxRotation`); scale is
    /// re-estimated from the distance walked since `anchor` (previous sign/turn) when long enough.
    func corrected(byTurn ev: TurnEvent, atVertex mapVertex: Vec2, mapHeadingAfter: Double,
                   anchor: (map: Vec2, ar: Vec2)?, maxRotation: Double = 30 * .pi / 180) -> Calibration {
        var out = self
        let rot = normalizeAngle(ev.arHeadingAfter - mapHeadingAfter)
        let theta = abs(normalizeAngle(rot - transform.theta)) <= maxRotation ? rot : transform.theta
        if let a = anchor {
            let md = a.map.distance(to: mapVertex), ad = a.ar.distance(to: ev.arPoint)
            if md >= 5 {
                let s = min(max(ad / md, Self.scaleRange.lowerBound), Self.scaleRange.upperBound)
                out.scale = 0.5 * scale + 0.5 * s
            }
        }
        out.transform = RigidTransform2D(theta: theta, translation: ev.arPoint - (mapVertex * out.scale).rotated(by: theta))
        return out
    }
}

/// A sign on the route the app asks the user to glance at, so it can re-check position automatically.
public struct RouteCheckpoint: Hashable, Sendable {
    public var checkpoint: Checkpoint
    public var alongMeters: Double
    /// True if the sign is on the user's left while walking the route.
    public var onLeft: Bool
}

public enum RouteCheckpoints {
    /// Signs at doors along the route, at least `spacingMeters` apart, excluding the first
    /// `skipFirstMeters` (just calibrated there) and the destination itself.
    public static func along(_ route: NavigationRoute, checkpoints: [Checkpoint],
                             spacingMeters: Double = 10, skipFirstMeters: Double = 6) -> [RouteCheckpoint] {
        let pts = route.positions
        guard pts.count >= 2 else { return [] }
        var cum = [0.0]
        for i in 1..<pts.count { cum.append(cum[i - 1] + pts[i].distance(to: pts[i - 1])) }
        let byNode = Dictionary(grouping: checkpoints.filter(\.isActive), by: \.nodeId)
        var out: [RouteCheckpoint] = []
        for (i, node) in route.nodeIds.enumerated() where i < route.nodeIds.count - 1 {
            guard cum[i] >= skipFirstMeters, let cps = byNode[node] else { continue }
            if let last = out.last, cum[i] - last.alongMeters < spacingMeters { continue }
            let dir = pts[min(i + 1, pts.count - 1)] - pts[max(i - 1, 0)]
            let cp = cps.sorted { $0.id < $1.id }[0]
            out.append(RouteCheckpoint(checkpoint: cp, alongMeters: cum[i],
                                       onLeft: dir.cross(Vec2.unit(heading: cp.expectedHeadingRadians)) > 0))
        }
        return out
    }
}

// MARK: - Hallway self-correction

public enum HallwaySnap {
    /// Directions (both ways) of hallway edges within `radius` of `mapPosition`.
    public static func hallwayHeadings(near mapPosition: Vec2, graph: NavigationGraph, radius: Double = 4) -> [Double] {
        var out: [Double] = []
        for e in graph.edges.values {
            guard let a = graph.position(of: e.fromNodeId), let b = graph.position(of: e.toNodeId) else { continue }
            let ab = b - a, l2 = ab.dot(ab)
            guard l2 > 0.25 else { continue }   // ignore tiny door-to-door links
            let t = min(1, max(0, (mapPosition - a).dot(ab) / l2))
            guard mapPosition.distance(to: a + ab * t) <= radius else { continue }
            out.append(ab.heading); out.append(normalizeAngle(ab.heading + .pi))
        }
        return out
    }
}

public extension Calibration {
    /// Self-correction while walking: hallways are straight, so a straight walk must run along one.
    /// Picks the nearby hallway direction closest to the (mis)calibrated walk direction, and if it is within
    /// `maxCorrection`, rotates the map so they agree exactly, pivoting about the walk's end point (where the
    /// user is now) unless `pivotMap` (a trusted point such as the last sign) is given, which also fixes the
    /// position drift the rotation error caused. Returns nil if no hallway qualifies.
    func snappedToHallway(arStart: Vec2, arEnd: Vec2, graph: NavigationGraph, pivotMap: Vec2? = nil,
                          minDistance: Double = 2.5, maxCorrection: Double = .pi / 4) -> (Calibration, correction: Double)? {
        let d = arEnd - arStart
        guard d.length >= minDistance else { return nil }
        let walkedMap = transform.mapHeading(fromAR: d.heading)
        let here = toMap(arEnd)
        let candidates = HallwaySnap.hallwayHeadings(near: here, graph: graph)
        guard let best = candidates.min(by: { abs(normalizeAngle($0 - walkedMap)) < abs(normalizeAngle($1 - walkedMap)) }) else { return nil }
        let correction = normalizeAngle(best - walkedMap)
        guard abs(correction) <= maxCorrection else { return nil }
        guard let fixed = refinedByWalk(arStart: arStart, arEnd: arEnd, mapDirection: best, pivotMap: pivotMap ?? here,
                                        minDistance: minDistance, maxCorrection: maxCorrection) else { return nil }
        return (fixed, correction)
    }
}

import Foundation

/// Bundled datasets shipped inside the package.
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
    /// Public rooms, sorted by room number (string order keeps leading zeros intact).
    var publicRooms: [Room] {
        rooms.filter(\.isPublic).sorted { $0.roomNumber.localizedStandardCompare($1.roomNumber) == .orderedAscending }
    }

    func room(_ id: EntityID) -> Room? { rooms.first { $0.id == id } }
    func floor(_ id: EntityID) -> Floor? { floors.first { $0.id == id } }
}

public extension Floor {
    /// Map heading of magnetic north: the measured value if the dataset has one, else the assumption
    /// that the plan is drawn north-up (90 deg) with Maryland's ~11 deg west magnetic declination.
    /// Walking straight down hallways corrects the remaining error (see CompassModel).
    var compassModel: CompassModel {
        CompassModel(northMapHeading: (magneticNorthMapHeadingDegrees ?? 101) * .pi / 180)
    }
}

public enum NavigationPlanner {
    /// Same-floor route from the user's tracked position to a destination room's doorway.
    public static func route(in dataset: BuildingDataset, from start: RouteStart, to room: Room,
                             policy: RoutingPolicy = .init()) throws -> NavigationRoute {
        let graph = NavigationGraph(dataset: dataset, floorId: room.floorId, policy: policy)
        return try graph.shortestRoute(from: start, to: room.doorwayNodeId)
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

public enum ArrivalPolicy {
    /// Arrived when little route remains and the user is near the route line (not on the other side of a wall).
    public static func hasArrived(_ p: RouteProgress, thresholdMeters: Double = 2.0, maxCrossTrackMeters: Double = 2.5) -> Bool {
        p.remainingMeters <= thresholdMeters && p.crossTrackMeters <= maxCrossTrackMeters
    }
}

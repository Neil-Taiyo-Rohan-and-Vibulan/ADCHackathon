import Foundation

// Compass-free navigation for the ideal case (the user always stays on the route):
//   progress along the route = steps x stride, corrected whenever the gyroscope sees the user
//   actually turn at one of the route's corners.

/// A corner of the route (where the direction changes by at least `RouteFollower.minTurnRadians`).
public struct RouteTurn: Hashable, Sendable {
    /// Index into `route.positions` / `route.nodeIds`.
    public var vertexIndex: Int
    /// Distance from the route start to the corner (metres).
    public var alongMeters: Double
    /// Signed turn angle, radians: positive = left.
    public var angle: Double
    public var kind: ManeuverKind
}

public struct RouteFollower: Sendable {
    public static let minTurnRadians = 35 * Double.pi / 180

    public let route: NavigationRoute
    public let turns: [RouteTurn]
    public let totalMeters: Double
    private let cum: [Double]

    public private(set) var alongMeters = 0.0
    public private(set) var stepCount = 0
    /// Multiplies the stride; learned each time a turn confirms where the user really is.
    public private(set) var strideScale = 1.0
    public var strideScaleRange = 0.7...1.3
    /// Turns already confirmed (or walked past); never matched again.
    public private(set) var passedTurns = 0
    private var anchorAlong = 0.0
    private var countedSinceAnchor = 0.0

    public init(route: NavigationRoute) {
        self.route = route
        let pts = route.positions
        var c = [0.0]
        for i in stride(from: 1, to: pts.count, by: 1) { c.append(c[i - 1] + pts[i].distance(to: pts[i - 1])) }
        self.cum = c
        self.totalMeters = c.last ?? 0
        var t: [RouteTurn] = []
        if pts.count >= 3 {
            for i in 1..<(pts.count - 1) {
                // Look past zero-length links (coincident doors) for the real directions in and out.
                guard let a = (0..<i).reversed().first(where: { pts[$0].distance(to: pts[i]) > 0.3 }),
                      let b = ((i + 1)..<pts.count).first(where: { pts[$0].distance(to: pts[i]) > 0.3 }) else { continue }
                let inV = pts[i] - pts[a], outV = pts[b] - pts[i]
                let ang = atan2(inV.cross(outV), inV.dot(outV))
                guard abs(ang) >= Self.minTurnRadians else { continue }
                if let last = t.last, abs(c[i] - last.alongMeters) < 0.3 { continue }   // same corner via a link
                t.append(RouteTurn(vertexIndex: i, alongMeters: c[i], angle: ang, kind: ManeuverBuilder.classify(turnRadians: ang)))
            }
        }
        self.turns = t
    }

    // MARK: State

    public var remainingMeters: Double { max(0, totalMeters - alongMeters) }
    public var hasArrived: Bool { remainingMeters <= 1.5 }

    /// Next corner ahead (not yet passed), if any.
    public var nextTurn: RouteTurn? { turns.dropFirst(passedTurns).first }
    public var distanceToNextTurn: Double? { nextTurn.map { max(0, $0.alongMeters - alongMeters) } }

    public var position: Vec2 { point(at: alongMeters) }
    /// Direction of travel at the current position (map radians), for route-up map rotation.
    public var heading: Double { heading(at: alongMeters) }

    public func point(at s: Double) -> Vec2 {
        let pts = route.positions
        guard pts.count >= 2 else { return pts.first ?? .zero }
        let s = min(max(s, 0), totalMeters)
        let i = segment(at: s)
        let len = cum[i + 1] - cum[i]
        return len > 1e-9 ? pts[i] + (pts[i + 1] - pts[i]) * ((s - cum[i]) / len) : pts[i + 1]
    }

    public func heading(at s: Double) -> Double {
        let pts = route.positions
        guard pts.count >= 2 else { return 0 }
        var i = segment(at: min(max(s, 0), totalMeters))
        while i < pts.count - 2, (pts[i + 1] - pts[i]).length < 0.3 { i += 1 }   // skip zero-length links
        return (pts[i + 1] - pts[i]).heading
    }

    /// Route polyline from `s` to the end (first point = the position at `s`).
    public func remainingPolyline(from s: Double? = nil) -> [Vec2] {
        let s = s ?? alongMeters
        let pts = route.positions
        guard pts.count >= 2 else { return pts }
        let i = segment(at: min(max(s, 0), totalMeters))
        return [point(at: s)] + pts[(i + 1)...]
    }

    private func segment(at s: Double) -> Int {
        let n = route.positions.count
        for i in 0..<(n - 1) where s <= cum[i + 1] + 1e-9 { return i }
        return max(0, n - 2)
    }

    // MARK: Updates

    /// One footstep.
    public mutating func step(strideMeters: Double) {
        stepCount += 1
        let d = strideMeters * strideScale
        alongMeters = min(totalMeters, alongMeters + d)
        countedSinceAnchor += d
        // A corner far behind us was missed by the gyro: stop waiting for it.
        while let t = nextTurn, alongMeters > t.alongMeters + 10 { passedTurns += 1 }
    }

    /// The gyro saw a real turn of `angle` radians (positive = left). If a corner with the same direction is
    /// within reach, the user is at that corner: snap progress there and learn the stride. Returns the corner.
    @discardableResult
    public mutating func turnDetected(angle: Double, behindMeters: Double = 10, aheadMeters: Double = 12) -> RouteTurn? {
        let candidates = turns.enumerated().dropFirst(passedTurns).filter { _, t in
            (t.angle > 0) == (angle > 0)
                && t.alongMeters >= alongMeters - behindMeters && t.alongMeters <= alongMeters + aheadMeters
        }
        guard let (index, turn) = candidates.min(by: { abs($0.element.alongMeters - alongMeters) < abs($1.element.alongMeters - alongMeters) })
        else { return nil }
        if countedSinceAnchor >= 6 {
            let actual = turn.alongMeters - anchorAlong
            let ratio = min(max(actual / countedSinceAnchor, 0.6), 1.6)
            let target = strideScale * ratio
            strideScale = min(max(strideScale + (target - strideScale) * 0.5, strideScaleRange.lowerBound), strideScaleRange.upperBound)
        }
        alongMeters = turn.alongMeters
        anchorAlong = turn.alongMeters
        countedSinceAnchor = 0
        passedTurns = index + 1
        return turn
    }

    /// Sets progress from an external source (ARKit tracker). Clamps to 0...total, keeps `stepCount`, and
    /// marks corners more than 1 m behind as passed (un-passes them when moving backward).
    public mutating func setProgress(_ meters: Double) {
        guard meters.isFinite else { return }
        alongMeters = min(max(meters, 0), totalMeters)
        anchorAlong = alongMeters
        countedSinceAnchor = 0
        passedTurns = turns.prefix { $0.alongMeters < alongMeters - 1 }.count
    }

    /// Instruction for leaving the start door: the user is facing the door (map heading `facing`).
    /// Returns the turn needed to face along the route's first hallway (positive = left).
    public func startTurn(facing: Double) -> Double { normalizeAngle(heading(at: 0) - facing) }
}

/// Detects real turns (about 90 degrees) from the gyroscope's yaw, which needs no compass.
/// Feed unwrapped or wrapped yaw (radians, positive = counter-clockwise = left) at ~50 Hz.
public struct YawTurnDetector: Sendable {
    public var minTurn = 55 * Double.pi / 180
    /// The new direction must be held this long (stable within `stableTolerance`) to count.
    public var settleSeconds = 0.6
    public var stableTolerance = 12 * Double.pi / 180

    private var reference: Double?
    private var lastRaw: Double?
    private var unwrapped = 0.0
    private var recent: [(t: TimeInterval, yaw: Double)] = []

    public init() {}
    public mutating func reset() { reference = nil; lastRaw = nil; unwrapped = 0; recent.removeAll() }

    /// Returns the signed turn angle when a turn completes.
    public mutating func add(yaw raw: Double, time t: TimeInterval) -> Double? {
        if let last = lastRaw { unwrapped += normalizeAngle(raw - last) } else { unwrapped = raw }
        lastRaw = raw
        recent.append((t, unwrapped))
        recent.removeAll { t - $0.t > settleSeconds }
        guard let ref = reference else { reference = unwrapped; return nil }
        let delta = unwrapped - ref
        guard let first = recent.first, t - first.t >= settleSeconds * 0.9 else { return nil }
        let values = recent.map(\.yaw)
        let stable = (values.max()! - values.min()!) <= stableTolerance
        if abs(delta) >= minTurn, stable {
            reference = unwrapped
            return delta
        }
        // Walking straight: follow slow gyro drift and hand sway.
        if abs(delta) < stableTolerance, stable { reference = ref + (unwrapped - ref) * 0.05 }
        return nil
    }
}

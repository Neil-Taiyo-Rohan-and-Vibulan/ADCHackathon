import Foundation

/// Compass-free progress along a route from ARKit horizontal camera positions (ideal case: the user
/// stays on the route). AR positions use Vec2(worldX, -worldZ). The unknown AR frame is
/// `arVec = mapVec.rotated(by: theta)` plus a translation.
///
/// Design:
///  - Before alignment progress = alongAnchor + |p - arAnchor| (walking forward on the first segment).
///    Alignment needs >= 2 m of straight AR motion over a straight stretch of route; otherwise the
///    window restarts at the current point (progress kept).
///  - Aligned: estimate = mapRef + (p - arRef).rotated(-theta), projected onto the route inside the window
///    [along - 6, along + 10]. Each update re-anchors (arRef = p) and moves the estimate toward the projected
///    point by gain = min(1, movedMetres / 3) (about a 3 m time constant) to cancel lateral drift.
///  - Theta refinement: every sampled 0.25 m of motion, when the last >= 2 m of AR motion is straight (>= 0.95)
///    and within 25 degrees of the current segment direction (either way), theta moves 20% toward exact.
public struct ARRouteTracker: Sendable {
    public static let alignDistance = 2.0
    public static let alignStraightness = 0.85
    public static let windowBehind = 6.0
    public static let windowAhead = 10.0
    public static let sampleSpacing = 0.25

    public let route: NavigationRoute
    public let totalMeters: Double

    public private(set) var alongMeters: Double
    public private(set) var theta: Double?
    public private(set) var movingBackward = false
    public var isAligned: Bool { theta != nil }
    public var position: Vec2 { follower.point(at: alongMeters) }
    public var heading: Double { follower.heading(at: alongMeters) }

    private let follower: RouteFollower
    private let cum: [Double]
    private var needsAnchor = true
    // Pre-alignment anchor / window.
    private var arAnchor = Vec2.zero
    private var alongAnchor: Double
    private var windowStart = Vec2.zero
    private var windowStartAlong = 0.0
    private var windowPath = 0.0
    // Aligned transform.
    private var arRef = Vec2.zero
    private var mapRef = Vec2.zero
    // Recent samples (every `sampleSpacing` of AR motion).
    private struct Sample: Sendable { var ar: Vec2; var along: Double; var path: Double }
    private var samples: [Sample] = []
    private var lastPoint = Vec2.zero

    public init(route: NavigationRoute, startAlong: Double = 0) {
        self.route = route
        let f = RouteFollower(route: route)
        self.follower = f
        var c = [0.0]
        for i in stride(from: 1, to: route.positions.count, by: 1) {
            c.append(c[i - 1] + route.positions[i].distance(to: route.positions[i - 1]))
        }
        self.cum = c
        self.totalMeters = c.last ?? 0
        let a = min(max(startAlong, 0), c.last ?? 0)
        self.alongMeters = a
        self.alongAnchor = a
    }

    public mutating func trackingInterrupted() { needsAnchor = true }

    public mutating func reset(toAlong: Double) {
        alongMeters = min(max(toAlong, 0), totalMeters)
        theta = nil
        movingBackward = false
        needsAnchor = true
    }

    public mutating func update(arPosition p: Vec2) {
        guard p.isFinite else { return }
        if needsAnchor { anchor(at: p); return }
        let moved = p.distance(to: lastPoint)
        lastPoint = p
        if let th = theta { updateAligned(p, theta: th, moved: moved) } else { updateUnaligned(p) }
    }

    // MARK: Anchoring

    private mutating func anchor(at p: Vec2) {
        needsAnchor = false
        lastPoint = p
        samples.removeAll(keepingCapacity: true)
        movingBackward = false
        if theta != nil {
            arRef = p; mapRef = follower.point(at: alongMeters)
        } else {
            arAnchor = p; alongAnchor = alongMeters
            restartWindow(at: p)
        }
        samples.append(Sample(ar: p, along: alongMeters, path: 0))
    }

    private mutating func restartWindow(at p: Vec2) {
        windowStart = p; windowStartAlong = alongMeters; windowPath = 0
        arAnchor = p; alongAnchor = alongMeters
    }

    // MARK: Not aligned

    private mutating func updateUnaligned(_ p: Vec2) {
        alongMeters = min(totalMeters, alongAnchor + p.distance(to: arAnchor))
        recordSample(p, aligned: false)
        let disp = p.distance(to: windowStart)
        if disp >= Self.alignDistance {
            let straight = windowPath > 0 ? disp / windowPath : 0
            let h0 = follower.heading(at: windowStartAlong)
            let h1 = follower.heading(at: alongMeters)
            let routeStraight = abs(normalizeAngle(h1 - h0)) < 10 * .pi / 180
                && abs(normalizeAngle(follower.heading(at: (windowStartAlong + alongMeters) / 2) - h0)) < 10 * .pi / 180
            if straight >= Self.alignStraightness && routeStraight {
                theta = normalizeAngle((p - windowStart).heading - h0)
                arRef = p; mapRef = follower.point(at: alongMeters)
                return
            }
            restartWindow(at: p)
        } else if windowPath > 3.5 {
            restartWindow(at: p)
        }
    }

    // MARK: Aligned

    private mutating func updateAligned(_ p: Vec2, theta th: Double, moved: Double) {
        let est = mapRef + (p - arRef).rotated(by: -th)
        let lo = max(0, alongMeters - Self.windowBehind), hi = min(totalMeters, alongMeters + Self.windowAhead)
        let (proj, along) = project(est, lo: lo, hi: hi)
        alongMeters = along
        let gain = min(1, moved / 3)
        arRef = p
        mapRef = est + (proj - est) * gain
        if recordSample(p, aligned: true) { refineTheta(p) }
        updateBackward()
    }

    private func project(_ q: Vec2, lo: Double, hi: Double) -> (Vec2, Double) {
        let pts = route.positions
        guard pts.count >= 2 else { return (pts.first ?? .zero, 0) }
        var best: (d: Double, pt: Vec2, along: Double)?
        for i in 0..<(pts.count - 1) {
            let len = cum[i + 1] - cum[i]
            guard len > 1e-9, cum[i + 1] >= lo, cum[i] <= hi else { continue }
            let a = pts[i], ab = pts[i + 1] - a
            let tMin = (max(lo, cum[i]) - cum[i]) / len, tMax = (min(hi, cum[i + 1]) - cum[i]) / len
            let t = min(max((q - a).dot(ab) / (len * len), tMin), tMax)
            let pt = a + ab * t
            let d = q.distance(to: pt)
            if best == nil || d < best!.d - 1e-9 { best = (d, pt, cum[i] + t * len) }
        }
        if let b = best { return (b.pt, b.along) }
        return (follower.point(at: alongMeters), alongMeters)
    }

    /// Adds a sample if the point moved `sampleSpacing` since the last one. Returns true when added.
    @discardableResult
    private mutating func recordSample(_ p: Vec2, aligned: Bool) -> Bool {
        guard let last = samples.last else { samples.append(Sample(ar: p, along: alongMeters, path: 0)); return true }
        let d = p.distance(to: last.ar)
        guard d >= Self.sampleSpacing else { return false }
        samples.append(Sample(ar: p, along: alongMeters, path: last.path + d))
        if !aligned { windowPath += d }
        if let newest = samples.last?.path {
            while samples.count > 2, newest - samples[1].path >= 3.0 { samples.removeFirst() }
        }
        return true
    }

    private mutating func refineTheta(_ p: Vec2) {
        guard let th = theta, let newest = samples.last else { return }
        // Oldest sample that still spans >= 2 m of AR path.
        guard let ref = samples.last(where: { newest.path - $0.path >= 2.0 }) else { return }
        let pathLen = newest.path - ref.path
        let disp = newest.ar - ref.ar
        guard disp.length / pathLen >= 0.95 else { return }
        let segH = follower.heading(at: newest.along)
        // The 2 m just walked must have stayed on one straight stretch of route.
        let a0 = min(newest.along, ref.along), a1 = max(newest.along, ref.along)
        guard abs(normalizeAngle(follower.heading(at: a0) - segH)) < 5 * .pi / 180,
              abs(normalizeAngle(follower.heading(at: a1) - segH)) < 5 * .pi / 180 else { return }
        let arH = disp.heading
        var target = normalizeAngle(arH - segH)               // walking forward
        let back = normalizeAngle(arH - segH - .pi)           // walking backward
        if abs(normalizeAngle(back - th)) < abs(normalizeAngle(target - th)) { target = back }
        let err = normalizeAngle(target - th)
        guard abs(err) <= 25 * .pi / 180 else { return }
        // Pivot about the current point so the estimate does not jump.
        let est = mapRef + (p - arRef).rotated(by: -th)
        arRef = p; mapRef = est
        theta = normalizeAngle(th + 0.2 * err)
    }

    private mutating func updateBackward() {
        guard let newest = samples.last else { return }
        let ref = samples.last(where: { newest.path - $0.path >= 1.5 }) ?? samples.first
        guard let r = ref, newest.path - r.path >= 0.75 else { movingBackward = false; return }
        movingBackward = alongMeters - r.along < -0.4
    }
}

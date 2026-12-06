import Foundation

// Coordinate conventions (SPECIFICATION.md "COORDINATES AND CALIBRATION"):
//  - Map: metres, X right, Y up, heading CCW from +X.
//  - Pixel -> map: mapX = (px - originX) * mpp ; mapY = (originY - py) * mpp
//  - ARKit world (right-handed, Y up, camera looks down -Z): horizontal = (worldX, -worldZ).
//  - Alignment: arPoint = R(theta) * mapPoint + t,  R = [[cos, -sin], [sin, cos]].

public struct Vec2: Codable, Hashable, Sendable, CustomStringConvertible {
    public var x: Double
    public var y: Double

    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    public init(x: Double, y: Double) { self.x = x; self.y = y }

    public static let zero = Vec2(0, 0)
    public static func + (a: Vec2, b: Vec2) -> Vec2 { Vec2(a.x + b.x, a.y + b.y) }
    public static func - (a: Vec2, b: Vec2) -> Vec2 { Vec2(a.x - b.x, a.y - b.y) }
    public static func * (a: Vec2, s: Double) -> Vec2 { Vec2(a.x * s, a.y * s) }
    public static func / (a: Vec2, s: Double) -> Vec2 { Vec2(a.x / s, a.y / s) }

    public func dot(_ o: Vec2) -> Double { x * o.x + y * o.y }
    /// z-component of the 3D cross product; positive when `o` is CCW from self.
    public func cross(_ o: Vec2) -> Double { x * o.y - y * o.x }
    public var length: Double { (x * x + y * y).squareRoot() }
    public var heading: Double { atan2(y, x) }
    public var isFinite: Bool { x.isFinite && y.isFinite }
    public func distance(to o: Vec2) -> Double { (self - o).length }
    public func rotated(by theta: Double) -> Vec2 {
        let c = cos(theta), s = sin(theta)
        return Vec2(c * x - s * y, s * x + c * y)
    }
    public static func unit(heading: Double) -> Vec2 { Vec2(cos(heading), sin(heading)) }
    public var description: String { String(format: "(%.3f, %.3f)", x, y) }
}

/// Wraps an angle to (-pi, pi].
public func normalizeAngle(_ a: Double) -> Double {
    var r = a.truncatingRemainder(dividingBy: 2 * .pi)
    if r <= -.pi { r += 2 * .pi }
    if r > .pi { r -= 2 * .pi }
    return r
}

public struct FloorPlanScale: Hashable, Sendable {
    public var metersPerPixel: Double
    public var originXPx: Double
    public var originYPx: Double

    public init(metersPerPixel: Double, originXPx: Double, originYPx: Double) {
        self.metersPerPixel = metersPerPixel; self.originXPx = originXPx; self.originYPx = originYPx
    }

    public func mapPoint(pixelX: Double, pixelY: Double) -> Vec2 {
        Vec2((pixelX - originXPx) * metersPerPixel, (originYPx - pixelY) * metersPerPixel)
    }

    public func pixel(for map: Vec2) -> (x: Double, y: Double) {
        (map.x / metersPerPixel + originXPx, originYPx - map.y / metersPerPixel)
    }
}

/// Rigid 2D transform from map frame to AR horizontal frame (fixed metric scale).
public struct RigidTransform2D: Hashable, Sendable, Codable {
    public var theta: Double
    public var translation: Vec2

    public init(theta: Double, translation: Vec2) {
        self.theta = normalizeAngle(theta); self.translation = translation
    }

    public static let identity = RigidTransform2D(theta: 0, translation: .zero)

    /// map -> AR
    public func apply(_ map: Vec2) -> Vec2 { map.rotated(by: theta) + translation }
    /// AR -> map
    public func applyInverse(_ ar: Vec2) -> Vec2 { (ar - translation).rotated(by: -theta) }
    public var inverse: RigidTransform2D {
        RigidTransform2D(theta: -theta, translation: (Vec2.zero - translation).rotated(by: -theta))
    }
    public func arHeading(fromMap h: Double) -> Double { normalizeAngle(h + theta) }
    public func mapHeading(fromAR h: Double) -> Double { normalizeAngle(h - theta) }
}

public enum ARProjection {
    /// AR world (x, y, z) -> horizontal plane (worldX, -worldZ).
    public static func horizontal(worldX: Double, worldZ: Double) -> Vec2 { Vec2(worldX, -worldZ) }

    /// Inverse of `horizontal`: returns (worldX, worldZ).
    public static func world(fromHorizontal p: Vec2) -> (x: Double, z: Double) { (p.x, -p.y) }

    /// Heading of the camera's forward vector (camera local -Z expressed in world) projected onto
    /// the horizontal plane. Returns nil when the phone points too steeply up/down
    /// (horizontal component < `minHorizontalFraction` of the vector length).
    public static func horizontalHeading(forwardX fx: Double, forwardY fy: Double, forwardZ fz: Double,
                                         minHorizontalFraction: Double = 0.5) -> Double? {
        let total = (fx * fx + fy * fy + fz * fz).squareRoot()
        guard total > 1e-9 else { return nil }
        let h = horizontal(worldX: fx, worldZ: fz)
        guard h.length / total >= minHorizontalFraction else { return nil }
        return h.heading
    }
}

public enum AlignmentError: Error, Equatable {
    case notEnoughPoints
    case baselineTooShort(meters: Double)
    case inconsistentDisplacement(mapMeters: Double, arMeters: Double)
    case degenerateConfiguration
    case scaleMismatch(ratio: Double)
    case nonFiniteInput
}

public struct AlignmentPair: Hashable, Sendable {
    public var map: Vec2
    public var ar: Vec2
    public init(map: Vec2, ar: Vec2) { self.map = map; self.ar = ar }
}

public struct AlignmentResult: Sendable {
    public var transform: RigidTransform2D
    public var residualsMeters: [Double]
    public var rmsResidualMeters: Double
}

public enum Alignment {
    /// Single checkpoint: user stands at known scan pose facing a known heading.
    public static func singleCheckpoint(knownMapPosition: Vec2, knownMapHeading: Double,
                                        observedARPosition: Vec2, observedARHeading: Double) throws -> RigidTransform2D {
        guard knownMapPosition.isFinite, observedARPosition.isFinite,
              knownMapHeading.isFinite, observedARHeading.isFinite else { throw AlignmentError.nonFiniteInput }
        let theta = normalizeAngle(observedARHeading - knownMapHeading)
        let t = observedARPosition - knownMapPosition.rotated(by: theta)
        return RigidTransform2D(theta: theta, translation: t)
    }

    /// Two known points observed in the same uninterrupted AR session.
    /// Rotation from displacement direction; translation from centroids.
    public static func twoCheckpoint(_ a: AlignmentPair, _ b: AlignmentPair,
                                     minBaselineMeters: Double = 3.0,
                                     maxDistanceMismatchMeters: Double = 0.75,
                                     maxDistanceMismatchFraction: Double = 0.15) throws -> AlignmentResult {
        guard a.map.isFinite, a.ar.isFinite, b.map.isFinite, b.ar.isFinite else { throw AlignmentError.nonFiniteInput }
        let dm = b.map - a.map, da = b.ar - a.ar
        guard dm.length >= minBaselineMeters else { throw AlignmentError.baselineTooShort(meters: dm.length) }
        let mismatch = abs(dm.length - da.length)
        if mismatch > maxDistanceMismatchMeters || mismatch / dm.length > maxDistanceMismatchFraction {
            throw AlignmentError.inconsistentDisplacement(mapMeters: dm.length, arMeters: da.length)
        }
        let theta = atan2(dm.cross(da), dm.dot(da))
        let cm = (a.map + b.map) / 2, ca = (a.ar + b.ar) / 2
        let tf = RigidTransform2D(theta: theta, translation: ca - cm.rotated(by: theta))
        return result(tf, pairs: [a, b])
    }

    /// Rigid least squares (2D Kabsch) with fixed metric scale. Use 3+ control points.
    public static func leastSquares(_ pairs: [AlignmentPair],
                                    minSpreadMeters: Double = 1.0,
                                    maxScaleDeviation: Double = 0.1) throws -> AlignmentResult {
        guard pairs.count >= 2 else { throw AlignmentError.notEnoughPoints }
        guard pairs.allSatisfy({ $0.map.isFinite && $0.ar.isFinite }) else { throw AlignmentError.nonFiniteInput }
        let n = Double(pairs.count)
        let cm = pairs.reduce(Vec2.zero) { $0 + $1.map } / n
        let ca = pairs.reduce(Vec2.zero) { $0 + $1.ar } / n
        var sCross = 0.0, sDot = 0.0, mm = 0.0, aa = 0.0, spread = 0.0
        for p in pairs {
            let m = p.map - cm, a = p.ar - ca
            sCross += m.cross(a); sDot += m.dot(a)
            mm += m.dot(m); aa += a.dot(a)
            spread = max(spread, m.length)
        }
        guard spread >= minSpreadMeters, mm > 1e-12 else { throw AlignmentError.degenerateConfiguration }
        let scale = (aa / mm).squareRoot()
        guard abs(scale - 1) <= maxScaleDeviation else { throw AlignmentError.scaleMismatch(ratio: scale) }
        let theta = atan2(sCross, sDot)
        let tf = RigidTransform2D(theta: theta, translation: ca - cm.rotated(by: theta))
        return result(tf, pairs: pairs)
    }

    /// Errors on points not used for fitting (held-out validation).
    public static func errors(of transform: RigidTransform2D, on pairs: [AlignmentPair]) -> [Double] {
        pairs.map { transform.apply($0.map).distance(to: $0.ar) }
    }

    private static func result(_ tf: RigidTransform2D, pairs: [AlignmentPair]) -> AlignmentResult {
        let r = errors(of: tf, on: pairs)
        let rms = (r.reduce(0) { $0 + $1 * $1 } / Double(r.count)).squareRoot()
        return AlignmentResult(transform: tf, residualsMeters: r, rmsResidualMeters: rms)
    }
}

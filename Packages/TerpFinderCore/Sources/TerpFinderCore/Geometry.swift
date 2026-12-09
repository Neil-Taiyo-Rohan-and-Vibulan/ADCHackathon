import Foundation

// Coordinate conventions:
//  - Map: metres, X right, Y up, heading radians CCW from +X.
//  - Pixel -> map: mapX = (px - originX) * mpp ; mapY = (originY - py) * mpp
//  - Compass: degrees clockwise from magnetic north; converted by CompassModel.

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

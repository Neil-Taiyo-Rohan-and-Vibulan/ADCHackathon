import Foundation

/// 2D map camera. Map: metres, X right, Y up. Screen: points, origin top-left, Y down.
/// `rotation` is how far the map is rotated CCW on screen (radians); 0 = north-up (map +Y is screen up).
public struct MapViewport: Hashable, Sendable {
    public var center: Vec2
    /// Screen points per map metre.
    public var zoom: Double
    public var rotation: Double
    public var screenWidth: Double
    public var screenHeight: Double

    public init(center: Vec2 = .zero, zoom: Double = 10, rotation: Double = 0, screenWidth: Double = 390, screenHeight: Double = 844) {
        self.center = center; self.zoom = zoom; self.rotation = rotation
        self.screenWidth = screenWidth; self.screenHeight = screenHeight
    }

    public static let northUpRotation = 0.0

    /// Rotation that makes `mapHeading` (radians CCW from +X) point straight up on screen.
    public static func headingUpRotation(forMapHeading h: Double) -> Double { normalizeAngle(.pi / 2 - h) }
    public func headingUpRotation(forMapHeading h: Double) -> Double { Self.headingUpRotation(forMapHeading: h) }

    /// Zoom (points per metre) at which `meters` of map span the screen width.
    public static func zoom(fittingMeters meters: Double, screenWidth: Double) -> Double { screenWidth / max(meters, 0.001) }

    public func screenPoint(for map: Vec2) -> (x: Double, y: Double) {
        let r = (map - center).rotated(by: rotation)
        return (screenWidth / 2 + r.x * zoom, screenHeight / 2 - r.y * zoom)
    }

    public func mapPoint(forScreenX x: Double, y: Double) -> Vec2 {
        let r = Vec2((x - screenWidth / 2) / zoom, (screenHeight / 2 - y) / zoom)
        return center + r.rotated(by: -rotation)
    }

    /// Angle to rotate a marker that is drawn pointing up, so it points along `mapHeading`
    /// on screen. Radians clockwise from screen-up (SwiftUI's positive rotation direction).
    public func markerScreenAngle(forMapHeading h: Double) -> Double { normalizeAngle(.pi / 2 - (h + rotation)) }
}

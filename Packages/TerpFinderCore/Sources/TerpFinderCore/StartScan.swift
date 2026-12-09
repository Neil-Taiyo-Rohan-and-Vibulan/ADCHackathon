import Foundation

// Pure helpers for the start-of-trip sign scan: compass direction of any phone axis, and room-number
// matching from OCR text.

public enum CompassMath {
    /// Compass heading (degrees clockwise from magnetic north, 0..<360) of a device-frame `axis`, given
    /// gravity and the calibrated magnetic field in the same device frame. Nil if the axis is nearly vertical
    /// or the inputs are degenerate. Camera direction = (0, 0, -1); top of the phone = (0, 1, 0).
    public static func heading(axis: (x: Double, y: Double, z: Double),
                               gravity g: (x: Double, y: Double, z: Double),
                               magnetic m: (x: Double, y: Double, z: Double)) -> Double? {
        func dot(_ a: (x: Double, y: Double, z: Double), _ b: (x: Double, y: Double, z: Double)) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }
        func cross(_ a: (x: Double, y: Double, z: Double), _ b: (x: Double, y: Double, z: Double)) -> (x: Double, y: Double, z: Double) {
            (a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
        }
        let gl = dot(g, g).squareRoot()
        guard gl > 1e-6 else { return nil }
        let down = (x: g.x / gl, y: g.y / gl, z: g.z / gl)
        let md = dot(m, down)
        let north = (x: m.x - md * down.x, y: m.y - md * down.y, z: m.z - md * down.z)
        let nl = dot(north, north).squareRoot()
        guard nl > 1e-6 else { return nil }
        let up = (x: -down.x, y: -down.y, z: -down.z)
        let east = cross(north, up)
        let al = dot(axis, axis).squareRoot()
        guard al > 1e-6 else { return nil }
        let n = dot(axis, north) / nl, e = dot(axis, east) / nl
        // Require at least ~30% of the axis to be horizontal.
        guard (n * n + e * e).squareRoot() / al > 0.3 else { return nil }
        let deg = atan2(e, n) * 180 / .pi
        return deg < 0 ? deg + 360 : deg
    }
}

public extension CompassModel {
    /// Compass model from a scanned door sign: the camera pointed in map direction `facingMapDegrees`
    /// (the room's `signFacingDegrees`) while the compass read `cameraCompassDegrees`.
    static func fromSign(facingMapDegrees: Double, cameraCompassDegrees: Double) -> CompassModel {
        // mapHeading = north - compass  =>  north = facing + compass
        CompassModel(northMapHeading: (facingMapDegrees + cameraCompassDegrees) * .pi / 180)
    }

    /// Angle between two models' north directions (radians, 0...pi).
    func difference(to other: CompassModel) -> Double { abs(normalizeAngle(northMapHeading - other.northMapHeading)) }
}

/// Finds room numbers in OCR text and confirms one after it is read consistently.
public struct RoomSignMatcher: Sendable {
    public let roomNumbers: Set<String>
    public var requiredReads = 2
    public var window: TimeInterval = 2.5
    private var reads: [(number: String, time: TimeInterval)] = []

    public init(roomNumbers: [String]) {
        self.roomNumbers = Set(roomNumbers.map(Self.normalize))
    }

    /// Uppercased letters and digits only ("6211 a" -> "6211A").
    public static func normalize(_ s: String) -> String {
        String(s.uppercased().filter { $0.isLetter || $0.isNumber })
    }

    /// Room numbers appearing as whole tokens (or a number followed by a separate one-letter suffix).
    public func candidates(in strings: [String]) -> [String] {
        var out: [String] = []
        for s in strings {
            let tokens = s.uppercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            for (i, t) in tokens.enumerated() {
                if i + 1 < tokens.count, tokens[i + 1].count == 1, roomNumbers.contains(t + tokens[i + 1]) { out.append(t + tokens[i + 1]) }
                else if roomNumbers.contains(t) { out.append(t) }
            }
        }
        return Array(Set(out)).sorted()
    }

    public mutating func reset() { reads.removeAll() }

    /// Feed one OCR result; returns a room number once exactly one has been read `requiredReads` times
    /// within `window` seconds.
    public mutating func add(_ strings: [String], at t: TimeInterval) -> String? {
        reads.removeAll { t - $0.time > window }
        let c = candidates(in: strings)
        guard c.count == 1 else { return nil }   // nothing, or ambiguous (several signs in view)
        reads.append((c[0], t))
        let n = reads.filter { $0.number == c[0] }.count
        return n >= requiredReads ? c[0] : nil
    }
}

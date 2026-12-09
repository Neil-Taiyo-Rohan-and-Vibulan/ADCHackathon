import Foundation

// Indoor position tracking without cameras or installed hardware:
//   pedestrian dead reckoning (steps + compass heading, phone held flat)
//   + map matching (the user can only be in a hallway; turns snap onto the next corridor)
//   + compass self-correction (walking straight along a hallway reveals the compass bias).

/// Detects footsteps from vertical acceleration (in g, gravity removed, up positive) sampled at ~50 Hz.
/// A step is a peak above `high` after the signal has dropped below `low`, at least `minInterval` apart.
public struct StepDetector: Sendable {
    public var high = 0.09
    public var low = 0.0
    public var minInterval: TimeInterval = 0.3
    /// Low-pass smoothing factor per sample (0...1); removes hand jitter.
    public var smoothing = 0.3

    private var filtered = 0.0
    private var armed = true
    private var lastStep: TimeInterval = -.infinity

    public init() {}

    public mutating func reset() { filtered = 0; armed = true; lastStep = -.infinity }

    /// Returns true when this sample completes a step.
    public mutating func add(verticalAcceleration a: Double, time t: TimeInterval) -> Bool {
        guard a.isFinite else { return false }
        filtered += smoothing * (a - filtered)
        if !armed {
            if filtered < low { armed = true }
            return false
        }
        guard filtered > high, t - lastStep >= minInterval else { return false }
        armed = false
        lastStep = t
        return true
    }
}

/// Converts compass headings (degrees clockwise from magnetic north) to map headings (radians CCW from +X).
public struct CompassModel: Hashable, Sendable {
    /// Map heading of magnetic north. North-up plan in Maryland: 90 deg + ~11 deg west declination.
    public var northMapHeading: Double
    /// How far self-correction has moved `northMapHeading` from its starting value (radians).
    public private(set) var totalCorrection = 0.0
    public var maxTotalCorrection = 50 * Double.pi / 180

    public init(northMapHeading: Double) { self.northMapHeading = normalizeAngle(northMapHeading) }

    public func mapHeading(compassDegrees: Double) -> Double {
        normalizeAngle(northMapHeading - compassDegrees * .pi / 180)
    }

    /// Nudges the model so that a heading measured as `measuredMap` reads as `trueMap`.
    public mutating func correct(measuredMap: Double, trueMap: Double, gain: Double) {
        let err = normalizeAngle(trueMap - measuredMap) * gain
        let next = totalCorrection + err
        guard abs(next) <= maxTotalCorrection else { return }
        totalCorrection = next
        northMapHeading = normalizeAngle(northMapHeading + err)
    }
}

/// The user's position constrained to the hallway graph, advanced one step at a time.
public struct GraphTracker: Sendable {
    public struct Config: Sendable {
        /// A step moves along the current hallway if its heading is within this angle of the hallway.
        public var alongTolerance = 50 * Double.pi / 180
        /// At a junction, the next hallway must be within this angle of the step heading.
        public var junctionTolerance = 50 * Double.pi / 180
        /// A heading that fits no hallway here (for `turnConfirmSteps` steps in a row) snaps to the junction
        /// within this graph distance, ahead or behind, whose corridor fits the new heading.
        public var cornerSnapMeters = 8.0
        public var cornerSnapTolerance = 40 * Double.pi / 180
        public var turnConfirmSteps = 2
        /// Stride self-correction at confirmed corners: walked distance vs. map distance since the last anchor.
        public var strideLearnMinMeters = 8.0
        public var strideGain = 0.5
        public var strideScaleRange = 0.75...1.25
        /// Compass self-correction: only on near-aligned steps along hallways at least this long.
        public var correctionTolerance = 25 * Double.pi / 180
        public var correctionMinEdgeMeters = 1.5
        public var correctionGain = 0.1
        /// Links shorter than this (doors at the same spot) are treated as part of the node.
        public var linkMeters = 0.3
        public init() {}
    }

    public enum StepOutcome: Equatable, Sendable {
        case moved
        case turnedAtCorner(nodeId: EntityID)
        case blocked   // heading fits no hallway nearby (e.g. stepping into a doorway); position kept
    }

    private struct Directed { let edgeId: EntityID; let from: EntityID; let to: EntityID; let length: Double; let heading: Double }

    public let graph: NavigationGraph
    public var config: Config
    public var compass: CompassModel

    /// Current edge and distance from the edge's `fromNodeId`.
    public private(set) var edgeId: EntityID
    public private(set) var distanceFromEdgeStart: Double
    public private(set) var stepCount = 0
    public private(set) var walkedMeters = 0.0
    /// Multiplies the caller's stride; learned at corners (1 = trust the stride).
    public private(set) var strideScale = 1.0
    /// Map distance moved since the last anchor (start or corner snap).
    private var metersSinceAnchor = 0.0
    /// Direction of the last move along the current edge (true = toward edge.toNodeId).
    private var lastForward = true
    private var misalignedSteps = 0

    /// Starts at a node (e.g. the doorway of the room the user is at).
    public init?(graph: NavigationGraph, startNodeId: EntityID, compass: CompassModel, config: Config = .init()) {
        self.graph = graph; self.compass = compass; self.config = config
        self.edgeId = ""; self.distanceFromEdgeStart = 0
        guard let first = outgoing(from: startNodeId).first else { return nil }
        place(on: first, offset: 0)
    }

    // MARK: Position

    public var edge: NavigationEdge { graph.edges[edgeId]! }
    public var edgeLength: Double { geometricLength(edge) }

    public var position: Vec2 {
        let e = edge, a = graph.nodes[e.fromNodeId]!.position, b = graph.nodes[e.toNodeId]!.position
        let len = a.distance(to: b)
        return len > 1e-9 ? a + (b - a) * (distanceFromEdgeStart / len) : a
    }

    /// Where routing should start from.
    public var routeStart: RouteStart {
        let len = edgeLength
        return .onEdge(edgeId: edgeId, fraction: len > 1e-9 ? min(1, max(0, distanceFromEdgeStart / len)) : 0)
    }

    /// Re-place the user at a node (manual "I'm at room X").
    public mutating func reset(toNode nodeId: EntityID) -> Bool {
        guard let first = outgoing(from: nodeId).first else { return false }
        place(on: first, offset: 0)
        metersSinceAnchor = 0; misalignedSteps = 0
        return true
    }

    // MARK: Steps

    /// One footstep of `strideMeters` taken while the phone's compass read `compassDegrees`.
    @discardableResult
    public mutating func step(compassDegrees: Double, strideMeters: Double) -> StepOutcome {
        let h = compass.mapHeading(compassDegrees: compassDegrees)
        let stride = strideMeters * strideScale
        stepCount += 1
        let e = edge
        let a = graph.nodes[e.fromNodeId]!.position, b = graph.nodes[e.toNodeId]!.position
        let len = a.distance(to: b)
        let eh = (b - a).heading
        let c = cos(normalizeAngle(h - eh))

        if len > config.linkMeters, abs(c) >= cos(config.alongTolerance) {
            misalignedSteps = 0
            let forward = c > 0
            let walkDir = forward ? eh : normalizeAngle(eh + .pi)
            if len >= config.correctionMinEdgeMeters, abs(normalizeAngle(h - walkDir)) <= config.correctionTolerance {
                compass.correct(measuredMap: h, trueMap: walkDir, gain: config.correctionGain)
            }
            advance(forward: forward, meters: stride, heading: h)
            walkedMeters += stride
            metersSinceAnchor += stride
            return .moved
        }

        // The heading fits no direction of this hallway. One odd step is sway; several mean a real turn.
        misalignedSteps += 1
        guard misalignedSteps >= config.turnConfirmSteps else { return .blocked }

        // Snap to the nearest junction (by walking distance, ahead or behind) with a corridor in the new
        // direction. Overshooting a corner or being short of it are both corrected here.
        guard let snap = nearestJunction(heading: h) else { return .blocked }
        // Learn the stride: we thought we'd walked metersSinceAnchor; the corner says it was +/- snap.distance.
        if metersSinceAnchor >= config.strideLearnMinMeters {
            let actual = metersSinceAnchor + (snap.ahead ? snap.distance : -snap.distance)
            let ratio = min(max(actual / metersSinceAnchor, 0.7), 1.3)
            let target = strideScale * ratio
            strideScale = min(max(strideScale + (target - strideScale) * config.strideGain,
                                  config.strideScaleRange.lowerBound), config.strideScaleRange.upperBound)
        }
        place(on: snap.edge, offset: 0)
        lastForward = snap.edge.from == edge.fromNodeId
        metersSinceAnchor = 0
        misalignedSteps = 0
        advance(forward: lastForward, meters: stride, heading: h)
        walkedMeters += stride
        metersSinceAnchor += stride
        return .turnedAtCorner(nodeId: snap.node)
    }

    /// Dijkstra along the graph from the current position (both directions) up to `cornerSnapMeters`.
    private func nearestJunction(heading h: Double) -> (node: EntityID, edge: Directed, distance: Double, ahead: Bool)? {
        let e = edge, len = edgeLength
        var best: [EntityID: (d: Double, ahead: Bool)] = [:]
        var queue: [(node: EntityID, d: Double, ahead: Bool)] = [
            (e.toNodeId, max(0, len - distanceFromEdgeStart), lastForward),
            (e.fromNodeId, distanceFromEdgeStart, !lastForward),
        ]
        while !queue.isEmpty {
            queue.sort { $0.d < $1.d }
            let cur = queue.removeFirst()
            guard cur.d <= config.cornerSnapMeters else { break }
            if let seen = best[cur.node], seen.d <= cur.d { continue }
            best[cur.node] = (cur.d, cur.ahead)
            let options = outgoing(from: cur.node)
            if let turn = bestAligned(options, heading: h, tolerance: config.cornerSnapTolerance) {
                return (cur.node, turn, cur.d, cur.ahead)
            }
            for o in options where o.edgeId != e.id { queue.append((o.to, cur.d + o.length, cur.ahead)) }
        }
        return nil
    }

    // MARK: Internals

    private mutating func place(on d: Directed, offset: Double) {
        edgeId = d.edgeId
        let len = geometricLength(edge)
        let o = min(max(offset, 0), len)
        distanceFromEdgeStart = d.from == edge.fromNodeId ? o : len - o
    }

    private mutating func advance(forward: Bool, meters: Double, heading h: Double) {
        var remaining = meters
        var fwd = forward
        for _ in 0..<32 {
            let len = edgeLength
            let room = fwd ? len - distanceFromEdgeStart : distanceFromEdgeStart
            if remaining <= room {
                distanceFromEdgeStart += fwd ? remaining : -remaining
                lastForward = fwd
                return
            }
            remaining -= room
            let node = fwd ? edge.toNodeId : edge.fromNodeId
            distanceFromEdgeStart = fwd ? len : 0
            let options = outgoing(from: node).filter { $0.edgeId != edgeId }
            guard let next = bestAligned(options, heading: h, tolerance: config.junctionTolerance) else { lastForward = fwd; return } // dead end: wait here
            place(on: next, offset: 0)
            fwd = next.from == edge.fromNodeId
        }
    }

    private func bestAligned(_ options: [Directed], heading h: Double, tolerance: Double) -> Directed? {
        options.filter { abs(normalizeAngle($0.heading - h)) <= tolerance }
            .min { abs(normalizeAngle($0.heading - h)) < abs(normalizeAngle($1.heading - h)) }
    }

    private func geometricLength(_ e: NavigationEdge) -> Double {
        graph.nodes[e.fromNodeId]!.position.distance(to: graph.nodes[e.toNodeId]!.position)
    }

    /// Real hallways leaving `nodeId`, looking through zero-length links between coincident doors.
    private func outgoing(from nodeId: EntityID) -> [Directed] {
        var cluster: Set<EntityID> = [nodeId], queue = [nodeId], out: [Directed] = []
        var seenEdges = Set<EntityID>()
        while let n = queue.popLast() {
            for arc in graph.neighbors(of: n) where !seenEdges.contains(arc.edgeId) {
                guard let p = graph.position(of: n), let q = graph.position(of: arc.to) else { continue }
                let len = p.distance(to: q)
                if len <= config.linkMeters {
                    seenEdges.insert(arc.edgeId)
                    if cluster.insert(arc.to).inserted { queue.append(arc.to) }
                } else {
                    out.append(Directed(edgeId: arc.edgeId, from: n, to: arc.to, length: len, heading: (q - p).heading))
                }
            }
        }
        // Remove edges that lead back into the cluster.
        return out.filter { !cluster.contains($0.to) }.sorted { $0.edgeId < $1.edgeId }
    }
}

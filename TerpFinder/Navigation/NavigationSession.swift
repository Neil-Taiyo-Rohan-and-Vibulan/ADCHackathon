import CoreMotion
import Combine
import UIKit
import TerpFinderCore

/// Camera-free navigation: steps + compass (phone held flat), matched onto the hallway graph.
/// No images, location or motion history are stored; only the learned compass offset per floor.
@MainActor
final class NavigationSession: ObservableObject {
    // MARK: Published UI state
    /// Radians, positive = turn left; smoothed along the shortest angle.
    @Published private(set) var displayedBearing = 0.0
    @Published private(set) var isFacingTarget = false
    @Published private(set) var remainingMeters = 0
    @Published private(set) var maneuverText = "Hold your phone flat and start walking"
    @Published private(set) var arrived = false
    @Published private(set) var compassNeedsCalibration = false
    @Published private(set) var unavailableMessage: String?
    @Published private(set) var debugText = ""
    @Published private(set) var toast: String?
    /// Room to point at for the one-tap "Align" (a door down the route's first hallway).
    @Published private(set) var alignRoom: Room?

    let dataset: BuildingDataset
    let destination: Room
    private(set) var startRoom: Room

    private let graph: NavigationGraph
    private var tracker: GraphTracker?
    private var detector = StepDetector()
    private let motion = CMMotionManager()
    private var route: NavigationRoute?
    private var lastHeadingDegrees: Double?
    private var lastUIUpdate = Date.distantPast
    private var lastSave = Date.distantPast
    private var toastToken = UUID()
    private let haptic = UIImpactFeedbackGenerator(style: .medium)

    /// Average adult walking stride; corner snapping corrects the accumulated distance error.
    private let strideMeters = 0.7

    var destinationTitle: String { "\(destination.roomNumber) · \(destination.displayName)" }
    private var compassKey: String { "compass.northMapHeading.\(destination.floorId)" }

    init(dataset: BuildingDataset, start: Room, destination: Room) {
        self.dataset = dataset
        self.startRoom = start
        self.destination = destination
        self.graph = NavigationGraph(dataset: dataset, floorId: destination.floorId)
        var compass = dataset.floor(destination.floorId)?.compassModel ?? CompassModel(northMapHeading: 101 * .pi / 180)
        if let saved = UserDefaults.standard.object(forKey: "compass.northMapHeading.\(destination.floorId)") as? Double {
            compass = CompassModel(northMapHeading: saved)
        }
        tracker = GraphTracker(graph: graph, startNodeId: start.doorwayNodeId, compass: compass)
        if tracker == nil { unavailableMessage = "Room \(start.roomNumber) isn't connected to a hallway on the map." }
        replan()
    }

    // MARK: Lifecycle

    func start() {
        guard tracker != nil else { return }
        guard motion.isDeviceMotionAvailable,
              CMMotionManager.availableAttitudeReferenceFrames().contains(.xMagneticNorthZVertical) else {
            unavailableMessage = "This device has no compass/motion sensors."
            return
        }
        motion.deviceMotionUpdateInterval = 1.0 / 50
        motion.showsDeviceMovementDisplay = true   // system compass-calibration prompt when needed
        motion.startDeviceMotionUpdates(using: .xMagneticNorthZVertical, to: .main) { [weak self] m, _ in
            guard let m else { return }
            MainActor.assumeIsolated { self?.handle(m) }
        }
    }

    func stop() {
        motion.stopDeviceMotionUpdates()
        saveCompass()
    }

    // MARK: User actions

    /// "I'm at room X": re-place the user (fixes any drift).
    func relocate(to room: Room) {
        guard var t = tracker, t.reset(toNode: room.doorwayNodeId) else { return }
        tracker = t
        startRoom = room
        arrived = false
        replan()
        showToast("Position set to room \(room.roomNumber)")
    }

    /// One-tap compass alignment: the user points the top of the phone toward `alignRoom`.
    func align() {
        guard var t = tracker, let room = alignRoom, let h = lastHeadingDegrees,
              let target = graph.position(of: room.doorwayNodeId) else { return }
        let v = target - t.position
        guard v.length > 1 else { return }
        // mapHeading = north - compass  =>  north = desired + compass
        t.compass = CompassModel(northMapHeading: v.heading + h * .pi / 180)
        tracker = t
        saveCompass()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        showToast("Compass aligned")
        updateGuidance()
    }

    // MARK: Sensor handling (50 Hz, main queue)

    private func handle(_ m: CMDeviceMotion) {
        compassNeedsCalibration = m.magneticField.accuracy == .uncalibrated
        if m.heading >= 0 { lastHeadingDegrees = m.heading }

        // Vertical acceleration (g, up positive): user acceleration projected on gravity.
        let g = m.gravity, a = m.userAcceleration
        let gLen = (g.x * g.x + g.y * g.y + g.z * g.z).squareRoot()
        if gLen > 0.5, !arrived,
           detector.add(verticalAcceleration: -(a.x * g.x + a.y * g.y + a.z * g.z) / gLen, time: m.timestamp),
           let h = lastHeadingDegrees, var t = tracker {
            let outcome = t.step(compassDegrees: h, strideMeters: strideMeters)
            tracker = t
            if case .turnedAtCorner = outcome { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            replan()
            if Date().timeIntervalSince(lastSave) > 5 { saveCompass() }
        }

        let now = Date()
        guard now.timeIntervalSince(lastUIUpdate) >= 1.0 / 20 else { return }
        lastUIUpdate = now
        updateGuidance()
    }

    /// Shortest route from the tracked position (reroutes automatically if the user wanders).
    private func replan() {
        guard let t = tracker else { return }
        route = try? NavigationPlanner.route(in: dataset, from: t.routeStart, to: destination)
        guard let r = route else { maneuverText = "No route from here"; return }
        remainingMeters = Int(r.distanceMeters.rounded())
        if r.distanceMeters <= 2 && !arrived {
            arrived = true
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            saveCompass()
        }
        alignRoom = Self.alignmentRoom(route: r, rooms: dataset.rooms, exclude: startRoom.id)
        let next = r.maneuvers.first { $0.kind != .depart && $0.kind != .straight }
        maneuverText = Self.describe(next)
        let comp = t.compass.totalCorrection * 180 / .pi
        debugText = String(format: "steps %d · %.0f m walked · compass fix %+.0f°", t.stepCount, t.walkedMeters, comp)
    }

    private func updateGuidance() {
        guard let t = tracker, let r = route, let h = lastHeadingDegrees, !arrived,
              let p = RouteProgress.compute(route: r, position: t.position),
              let g = Guidance.compute(route: r, progress: p, userMapPosition: t.position,
                                       userMapHeading: t.compass.mapHeading(compassDegrees: h)) else { return }
        displayedBearing = normalizeAngle(displayedBearing + normalizeAngle(g.relativeBearing - displayedBearing) * 0.3)
        if g.isFacingTarget && !isFacingTarget { haptic.impactOccurred() }
        isFacingTarget = g.isFacingTarget
    }

    private func saveCompass() {
        lastSave = Date()
        if let t = tracker { UserDefaults.standard.set(t.compass.northMapHeading, forKey: compassKey) }
    }

    private func showToast(_ text: String) {
        let token = UUID()
        toastToken = token; toast = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if self?.toastToken == token { self?.toast = nil }
        }
    }

    // MARK: Text

    /// The room farthest down the route's first straight hallway (at least 4 m away): a visible door to point at.
    private static func alignmentRoom(route: NavigationRoute, rooms: [Room], exclude: EntityID) -> Room? {
        let pts = route.positions
        guard pts.count >= 2 else { return nil }
        let dir = (pts[1] - pts[0]).heading
        var best: Room?
        for i in 1..<pts.count {
            let seg = pts[i] - pts[i - 1]
            guard seg.length < 0.3 || abs(normalizeAngle(seg.heading - dir)) < 0.35 else { break }
            guard pts[i].distance(to: pts[0]) >= 4 else { continue }
            if let r = rooms.first(where: { $0.doorwayNodeId == route.nodeIds[i] && $0.id != exclude }) { best = r }
        }
        return best
    }

    private static func describe(_ m: Maneuver?) -> String {
        guard let m else { return "Continue straight" }
        switch m.kind {
        case .depart, .straight: return "Continue straight"
        case .left: return "Then turn left"
        case .slightLeft: return "Then bear left"
        case .right: return "Then turn right"
        case .slightRight: return "Then bear right"
        case .uTurn: return "Then turn around"
        case .arrive: return "Destination ahead"
        }
    }
}

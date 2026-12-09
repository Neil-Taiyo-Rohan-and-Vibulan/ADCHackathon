import CoreMotion
import Combine
import UIKit
import TerpFinderCore

/// 1. Scan: the camera reads the door sign of the room you're next to -> start position, and the
///    direction the camera faced -> compass alignment.
/// 2. Navigate: steps + compass (phone held flat), matched onto the hallway graph.
/// No images, location or motion history are stored; only the learned compass offset per floor.
@MainActor
final class NavigationSession: ObservableObject {
    enum Phase: Equatable { case scanning, navigating, arrived }

    // MARK: Published UI state
    @Published private(set) var phase: Phase = .scanning
    /// Radians, positive = turn left; smoothed along the shortest angle.
    @Published private(set) var displayedBearing = 0.0
    @Published private(set) var isFacingTarget = false
    @Published private(set) var remainingMeters = 0
    @Published private(set) var maneuverText = ""
    @Published private(set) var compassNeedsCalibration = false
    @Published private(set) var unavailableMessage: String?
    @Published private(set) var debugText = ""
    @Published private(set) var toast: String?
    /// Latest text the camera read while scanning (feedback), and a room-like number not on this floor.
    @Published private(set) var lastReadText = ""
    /// Room to point at for the one-tap "Align" (a door down the route's first hallway).
    @Published private(set) var alignRoom: Room?
    @Published private(set) var startRoom: Room?
    // Map state (updated at the UI throttle)
    @Published private(set) var floor: Floor?
    @Published private(set) var userMapPosition: Vec2?
    /// Smoothed, map radians CCW from +X.
    @Published private(set) var userMapHeading: Double?
    @Published private(set) var routePositions: [Vec2] = []
    @Published private(set) var plannedRoutePositions: [Vec2] = []
    @Published private(set) var destinationPosition: Vec2?
    /// Hallway graph edges as segments (fallback map drawing when there is no floor image).
    let hallwaySegments: [[Vec2]]

    let dataset: BuildingDataset
    let destination: Room
    let floorRooms: [Room]
    let scanner = SignScanner()

    private let graph: NavigationGraph
    private var tracker: GraphTracker?
    private var detector = StepDetector()
    private var matcher: RoomSignMatcher
    private let motion = CMMotionManager()
    private var route: NavigationRoute?
    /// Heading of the top of the phone (walking, phone flat) and of the camera (scanning), degrees from magnetic north.
    private var topHeading: Double?
    private var cameraHeading: Double?
    private var smoothedMapHeading: Double?
    private var lastUIUpdate = Date.distantPast
    private var lastSave = Date.distantPast
    private var toastToken = UUID()
    private let haptic = UIImpactFeedbackGenerator(style: .medium)

    /// Average adult walking stride; corner snapping corrects the accumulated distance error.
    private let strideMeters = 0.7
    /// A sign-based compass reading further than this from the expected one is ignored (oblique read).
    private let maxSignDisagreement = 45 * Double.pi / 180

    var destinationTitle: String { "\(destination.roomNumber) · \(destination.displayName)" }
    private var compassKey: String { "compass.northMapHeading.\(destination.floorId)" }

    init(dataset: BuildingDataset, destination: Room) {
        self.dataset = dataset
        self.destination = destination
        self.floorRooms = dataset.publicRooms.filter { $0.floorId == destination.floorId }
        let graph = NavigationGraph(dataset: dataset, floorId: destination.floorId)
        self.graph = graph
        self.floor = dataset.floor(destination.floorId)
        self.destinationPosition = graph.position(of: destination.doorwayNodeId)
        self.hallwaySegments = graph.edges.values.compactMap { e in
            guard let a = graph.position(of: e.fromNodeId), let b = graph.position(of: e.toNodeId) else { return nil }
            return [a, b]
        }
        self.matcher = RoomSignMatcher(roomNumbers: floorRooms.map(\.roomNumber))
        scanner.onText = { [weak self] strings in MainActor.assumeIsolated { self?.handleOCR(strings) } }
    }

    /// Compass model to use when nothing better is known: learned value for this floor, else the plan's.
    private var referenceCompass: CompassModel {
        if let saved = UserDefaults.standard.object(forKey: compassKey) as? Double { return CompassModel(northMapHeading: saved) }
        return dataset.floor(destination.floorId)?.compassModel ?? CompassModel(northMapHeading: 101 * .pi / 180)
    }

    // MARK: Lifecycle

    func start() {
        #if targetEnvironment(simulator)
        // The simulator has no compass or accelerometer: auto-walk the route so the map can be previewed.
        topHeading = 0
        if phase == .scanning { scanner.start() }
        demoTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.demoStep() }
        }
        return
        #endif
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
        if phase == .scanning { scanner.start() }
    }

    func stop() {
        #if targetEnvironment(simulator)
        demoTimer?.invalidate()
        #endif
        motion.stopDeviceMotionUpdates()
        scanner.stop()
        saveCompass()
    }

    // MARK: User actions

    /// Back to the camera to scan a sign (fixes position and compass).
    func rescan() {
        matcher.reset()
        plannedRoutePositions = []
        lastReadText = ""
        phase = .scanning
        scanner.start()
    }

    /// Leave a mid-trip rescan without changing anything.
    func cancelRescan() {
        guard tracker != nil else { return }
        scanner.stop()
        phase = .navigating
    }

    /// Manual start / "I'm at room X": position only; the compass is kept.
    func setStart(_ room: Room) { begin(at: room, compass: tracker?.compass ?? referenceCompass, note: "Position set to room \(room.roomNumber)") }

    /// One-tap compass alignment: the user points the top of the phone toward `alignRoom`.
    func align() {
        guard var t = tracker, let room = alignRoom, let h = topHeading,
              let target = graph.position(of: room.doorwayNodeId) else { return }
        let v = target - t.position
        guard v.length > 1 else { return }
        t.compass = CompassModel(northMapHeading: v.heading + h * .pi / 180)   // north = desired + compass
        tracker = t
        saveCompass()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        showToast("Compass aligned")
        updateGuidance()
    }

    // MARK: Scanning

    private func handleOCR(_ strings: [String]) {
        guard phase == .scanning else { return }
        lastReadText = strings.joined(separator: " ")
        guard let number = matcher.add(strings, at: Date().timeIntervalSince1970),
              let room = floorRooms.first(where: { RoomSignMatcher.normalize($0.roomNumber) == number }) else { return }
        var compass = tracker?.compass ?? referenceCompass
        var note = "Starting at room \(room.roomNumber)"
        if let facing = room.signFacingDegrees, let cam = cameraHeading {
            let fromSign = CompassModel.fromSign(facingMapDegrees: facing, cameraCompassDegrees: cam)
            if fromSign.difference(to: compass) <= maxSignDisagreement {
                compass = fromSign
                note += " · direction set"
            }
        }
        begin(at: room, compass: compass, note: note)
    }

    private func begin(at room: Room, compass: CompassModel, note: String) {
        guard let t = GraphTracker(graph: graph, startNodeId: room.doorwayNodeId, compass: compass) else {
            showToast("Room \(room.roomNumber) isn't connected to a hallway on the map"); return
        }
        tracker = t
        startRoom = room
        plannedRoutePositions = []
        smoothedMapHeading = nil
        scanner.stop()
        detector.reset()
        phase = .navigating
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        showToast(note)
        saveCompass()
        replan()
        updateMap()
    }

    // MARK: Sensor handling (50 Hz, main queue)

    private func handle(_ m: CMDeviceMotion) {
        compassNeedsCalibration = m.magneticField.accuracy == .uncalibrated
        let g = (x: m.gravity.x, y: m.gravity.y, z: m.gravity.z)
        let f = m.magneticField.field
        let mag = (x: f.x, y: f.y, z: f.z)
        if let h = CompassMath.heading(axis: (0, 1, 0), gravity: g, magnetic: mag) {
            // Low-pass along the shortest angle (~0.3 s): removes hand sway and sensor noise.
            if let prev = topHeading {
                let d = (h - prev + 540).truncatingRemainder(dividingBy: 360) - 180
                topHeading = (prev + d * 0.08 + 360).truncatingRemainder(dividingBy: 360)
            } else { topHeading = h }
        }
        cameraHeading = CompassMath.heading(axis: (0, 0, -1), gravity: g, magnetic: mag)

        guard phase == .navigating else { return }
        // Vertical acceleration (g, up positive): user acceleration projected on gravity.
        let a = m.userAcceleration
        let gLen = (g.x * g.x + g.y * g.y + g.z * g.z).squareRoot()
        if gLen > 0.5,
           detector.add(verticalAcceleration: -(a.x * g.x + a.y * g.y + a.z * g.z) / gLen, time: m.timestamp),
           let h = topHeading, var t = tracker {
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
        if r.distanceMeters <= 2 {
            if phase != .arrived {
                phase = .arrived
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                saveCompass()
            }
            return
        }
        if plannedRoutePositions.isEmpty { plannedRoutePositions = r.positions }
        alignRoom = Self.alignmentRoom(route: r, rooms: floorRooms, exclude: startRoom?.id)
        maneuverText = Self.describe(r.maneuvers.first { $0.kind != .depart && $0.kind != .straight })
        debugText = String(format: "steps %d · %.0f m · compass fix %+.0f° · stride ×%.2f",
                           t.stepCount, t.walkedMeters, t.compass.totalCorrection * 180 / .pi, t.strideScale)
    }

    #if targetEnvironment(simulator)
    private var demoTimer: Timer?
    /// Simulator only: one step toward the next route point, as if the compass pointed that way.
    private func demoStep() {
        guard phase == .navigating, var t = tracker, let r = route,
              let next = r.positions.first(where: { $0.distance(to: t.position) > 0.5 }) else { return }
        let h = (next - t.position).heading
        var deg = (t.compass.northMapHeading - h) * 180 / .pi
        deg = (deg.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        topHeading = deg
        t.step(compassDegrees: deg, strideMeters: strideMeters)
        tracker = t
        replan()
        updateGuidance()
    }
    #endif

    /// Publishes position, smoothed heading and remaining route for the map.
    private func updateMap() {
        guard let t = tracker else { return }
        userMapPosition = t.position
        if let h = topHeading {
            let target = t.compass.mapHeading(compassDegrees: h)
            let cur = smoothedMapHeading ?? target
            let next = smoothedMapHeading == nil ? target : normalizeAngle(cur + normalizeAngle(target - cur) * 0.25)
            smoothedMapHeading = next
            userMapHeading = next
        }
        if let r = route {
            var pts = r.positions
            if !pts.isEmpty { pts[0] = t.position }
            routePositions = pts
        }
    }

    private func updateGuidance() {
        updateMap()
        guard phase == .navigating, let t = tracker, let r = route, let h = topHeading,
              let p = RouteProgress.compute(route: r, position: t.position),
              let g = Guidance.compute(route: r, progress: p, userMapPosition: t.position,
                                       userMapHeading: t.compass.mapHeading(compassDegrees: h)) else { return }
        // Ease the arrow toward the target (~0.5 s) so it turns smoothly instead of snapping.
        displayedBearing = normalizeAngle(displayedBearing + normalizeAngle(g.relativeBearing - displayedBearing) * 0.1)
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
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if self?.toastToken == token { self?.toast = nil }
        }
    }

    // MARK: Text

    /// The room farthest down the route's first straight hallway (at least 4 m away): a visible door to point at.
    private static func alignmentRoom(route: NavigationRoute, rooms: [Room], exclude: EntityID?) -> Room? {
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

import CoreMotion
import Combine
import UIKit
import TerpFinderCore

/// 1. Scan: the camera reads the door sign of the room you're next to -> start of the route.
/// 2. Navigate (ideal case: the user stays on the route): progress = steps x stride, snapped to a corner
///    whenever the gyroscope sees the user turn there. No compass, no rerouting.
/// Nothing is stored or uploaded.
@MainActor
final class NavigationSession: ObservableObject {
    enum Phase: Equatable { case scanning, navigating, arrived }

    // MARK: Published UI state
    @Published private(set) var phase: Phase = .scanning
    @Published private(set) var remainingMeters = 0
    /// Banner: the next instruction and the distance to it.
    @Published private(set) var maneuverText = ""
    @Published private(set) var maneuverKind: ManeuverKind = .straight
    @Published private(set) var maneuverDistance: Int?
    @Published private(set) var unavailableMessage: String?
    @Published private(set) var debugText = ""
    @Published private(set) var toast: String?
    @Published private(set) var lastReadText = ""
    @Published private(set) var startRoom: Room?
    // Map state
    @Published private(set) var floor: Floor?
    @Published private(set) var userMapPosition: Vec2?
    /// Direction of travel along the route (map radians, smoothed): drives route-up rotation and the marker.
    @Published private(set) var userMapHeading: Double?
    @Published private(set) var routePositions: [Vec2] = []
    @Published private(set) var plannedRoutePositions: [Vec2] = []
    @Published private(set) var destinationPosition: Vec2?
    /// Google Maps-style white turn arrow (map polyline through the next corner), when the corner is close.
    @Published private(set) var turnArrow: [Vec2] = []
    let hallwaySegments: [[Vec2]]

    let dataset: BuildingDataset
    let destination: Room
    let floorRooms: [Room]
    let scanner = SignScanner()

    private let graph: NavigationGraph
    private var follower: RouteFollower?
    private var steps = StepDetector()
    private var yawTurns = YawTurnDetector()
    private var matcher: RoomSignMatcher
    private let motion = CMMotionManager()
    /// "Facing the door, turn left/right" until the user has walked a few steps.
    private var startInstruction: String?
    private var lastUIUpdate = Date.distantPast
    private var toastToken = UUID()

    /// Average adult walking stride; corrected at every confirmed corner.
    private let strideMeters = 0.7
    /// Show the turn arrow when the corner is this close.
    private let turnArrowRange = 25.0

    var destinationTitle: String { "\(destination.roomNumber) · \(destination.displayName)" }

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

    // MARK: Lifecycle

    func start() {
        if phase == .scanning { scanner.start() }
        #if targetEnvironment(simulator)
        // No motion sensors in the simulator: auto-walk the route so the map can be previewed.
        demoTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.demoStep() }
        }
        return
        #endif
        guard motion.isDeviceMotionAvailable else {
            unavailableMessage = "This device has no motion sensors."
            return
        }
        motion.deviceMotionUpdateInterval = 1.0 / 50
        // Gyroscope + accelerometer only: no magnetometer, so no compass errors or calibration prompts.
        motion.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: .main) { [weak self] m, _ in
            guard let m else { return }
            MainActor.assumeIsolated { self?.handle(m) }
        }
    }

    func stop() {
        #if targetEnvironment(simulator)
        demoTimer?.invalidate()
        #endif
        motion.stopDeviceMotionUpdates()
        scanner.stop()
    }

    // MARK: User actions

    func rescan() {
        matcher.reset()
        lastReadText = ""
        phase = .scanning
        scanner.start()
    }

    func cancelRescan() {
        guard follower != nil else { return }
        scanner.stop()
        phase = .navigating
    }

    /// Manual start / "I'm at room X": the route restarts from that room.
    func setStart(_ room: Room) { begin(at: room, note: "Starting at room \(room.roomNumber)") }

    // MARK: Scanning

    private func handleOCR(_ strings: [String]) {
        guard phase == .scanning else { return }
        lastReadText = strings.joined(separator: " ")
        guard let number = matcher.add(strings, at: Date().timeIntervalSince1970),
              let room = floorRooms.first(where: { RoomSignMatcher.normalize($0.roomNumber) == number }) else { return }
        begin(at: room, note: "Starting at room \(room.roomNumber)")
    }

    private func begin(at room: Room, note: String) {
        guard let route = try? graph.shortestRoute(from: .node(room.doorwayNodeId), to: destination.doorwayNodeId) else {
            showToast("No route from room \(room.roomNumber)"); return
        }
        let f = RouteFollower(route: route)
        follower = f
        startRoom = room
        plannedRoutePositions = route.positions
        userMapHeading = f.heading
        startInstruction = Self.startText(follower: f, room: room)
        scanner.stop()
        steps.reset()
        yawTurns.reset()
        phase = f.hasArrived ? .arrived : .navigating
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        showToast(note)
        refresh(smooth: false)
    }

    // MARK: Sensors (50 Hz, main queue)

    private func handle(_ m: CMDeviceMotion) {
        guard phase == .navigating, var f = follower else { return }
        var changed = false
        let g = m.gravity, a = m.userAcceleration
        let gLen = (g.x * g.x + g.y * g.y + g.z * g.z).squareRoot()
        if gLen > 0.5, steps.add(verticalAcceleration: -(a.x * g.x + a.y * g.y + a.z * g.z) / gLen, time: m.timestamp) {
            f.step(strideMeters: strideMeters)
            changed = true
        }
        // The first turn (leaving the start door) isn't a route corner: ignore turns for the first few steps.
        if let turn = yawTurns.add(yaw: m.attitude.yaw, time: m.timestamp), f.stepCount >= 4, f.turnDetected(angle: turn) != nil {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            changed = true
        }
        follower = f
        let now = Date()
        if changed || now.timeIntervalSince(lastUIUpdate) >= 1.0 / 20 {
            lastUIUpdate = now
            refresh(smooth: true)
        }
    }

    #if targetEnvironment(simulator)
    private var demoTimer: Timer?
    /// Simulator only: one step per tick, and a "gyro turn" at each corner.
    private func demoStep() {
        guard phase == .navigating, var f = follower else { return }
        f.step(strideMeters: strideMeters)
        if let t = f.nextTurn, f.alongMeters >= t.alongMeters - 0.3 { f.turnDetected(angle: t.angle) }
        follower = f
        refresh(smooth: true)
    }
    #endif

    /// Publishes progress, banner and map state from the follower.
    private func refresh(smooth: Bool) {
        guard let f = follower else { return }
        if f.hasArrived {
            if phase != .arrived {
                phase = .arrived
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
            remainingMeters = 0
            turnArrow = []
            routePositions = []
            userMapPosition = f.position
            return
        }
        remainingMeters = Int(f.remainingMeters.rounded())
        userMapPosition = f.position
        routePositions = f.remainingPolyline()
        // Route-up: ease the rotation toward the current hallway so corners turn smoothly.
        let target = f.heading
        if smooth, let cur = userMapHeading {
            userMapHeading = normalizeAngle(cur + normalizeAngle(target - cur) * 0.15)
        } else {
            userMapHeading = target
        }

        if f.stepCount >= 4 { startInstruction = nil }
        if let text = startInstruction {
            maneuverText = text
            maneuverKind = .depart
            maneuverDistance = nil
            turnArrow = []
        } else if let t = f.nextTurn, let d = f.distanceToNextTurn {
            maneuverKind = t.kind
            maneuverDistance = Int(d.rounded())
            maneuverText = Self.turnText(t.kind)
            turnArrow = d <= turnArrowRange ? Self.arrowPolyline(f, at: t) : []
        } else {
            maneuverKind = .arrive
            maneuverDistance = Int(f.remainingMeters.rounded())
            maneuverText = "\(destination.roomNumber) is ahead"
            turnArrow = []
        }
        debugText = String(format: "steps %d · %.0f / %.0f m · stride ×%.2f",
                           f.stepCount, f.alongMeters, f.totalMeters, f.strideScale)
    }

    private func showToast(_ text: String) {
        let token = UUID()
        toastToken = token; toast = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if self?.toastToken == token { self?.toast = nil }
        }
    }

    // MARK: Text & shapes

    /// Arrow through a corner: 4 m of the hallway before it, the corner, 4 m of the hallway after it.
    private static func arrowPolyline(_ f: RouteFollower, at t: RouteTurn) -> [Vec2] {
        let before = f.point(at: max(0, t.alongMeters - 4))
        let after = f.point(at: min(f.totalMeters, t.alongMeters + 4))
        return [before, f.point(at: t.alongMeters), after]
    }

    private static func startText(follower f: RouteFollower, room: Room) -> String {
        guard let facing = room.signFacingDegrees else { return "Follow the red line" }
        let turn = f.startTurn(facing: facing * .pi / 180) * 180 / .pi
        switch turn {
        case 45...135: return "Facing \(room.roomNumber)'s door, turn left"
        case -135 ... -45: return "Facing \(room.roomNumber)'s door, turn right"
        case -45..<45: return "Walk straight ahead"
        default: return "Turn around and walk away from \(room.roomNumber)"
        }
    }

    private static func turnText(_ k: ManeuverKind) -> String {
        switch k {
        case .left: return "Turn left"
        case .slightLeft: return "Bear left"
        case .right: return "Turn right"
        case .slightRight: return "Bear right"
        case .uTurn: return "Turn around"
        default: return "Continue straight"
        }
    }
}

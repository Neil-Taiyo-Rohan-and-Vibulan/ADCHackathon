import ARKit
import CoreMotion
import Combine
import UIKit
import TerpFinderCore

/// 1. Scan: the camera reads the door sign of the room you're next to -> start of the route.
/// 2. Navigate (ideal case: the user stays on the route), one leg per floor:
///    - ARKit (camera + motion, no compass) measures real movement; it is projected onto the route, so
///      forward adds progress and walking back removes it. The AR-to-map rotation is learned from the
///      first couple of metres walked.
///    - If ARKit tracking is lost, steps + gyro-confirmed corners keep progress going until it recovers.
/// 3. Stairs: navigation pauses at the stairwell; the barometer detects the floor change (or the user taps).
/// Camera frames are only used live on-device; nothing is stored or uploaded.
@MainActor
final class NavigationSession: NSObject, ObservableObject, ARSessionDelegate {
    enum Phase: Equatable {
        case scanning
        case navigating
        /// Paused in the stairwell between legs.
        case stairs(toFloor: String, goingDown: Bool)
        case arrived
    }

    // MARK: Published UI state
    @Published private(set) var phase: Phase = .scanning
    @Published private(set) var remainingMeters = 0
    @Published private(set) var maneuverText = ""
    @Published private(set) var maneuverKind: ManeuverKind = .straight
    @Published private(set) var maneuverDistance: Int?
    @Published private(set) var unavailableMessage: String?
    @Published private(set) var debugText = ""
    @Published private(set) var toast: String?
    @Published private(set) var lastReadText = ""
    @Published private(set) var startRoom: Room?
    /// "Floor 6 → Floor 5" style progress through a multi-floor trip (nil for single-floor trips).
    @Published private(set) var legLabel: String?
    // Map state (current leg's floor)
    @Published private(set) var floor: Floor?
    @Published private(set) var hallwaySegments: [[Vec2]] = []
    @Published private(set) var userMapPosition: Vec2?
    /// Direction of travel along the route (map radians, smoothed): drives route-up rotation and the marker.
    @Published private(set) var userMapHeading: Double?
    @Published private(set) var routePositions: [Vec2] = []
    @Published private(set) var plannedRoutePositions: [Vec2] = []
    /// End of the current leg: the destination door, or the stairwell door on a multi-floor trip.
    @Published private(set) var destinationPosition: Vec2?
    @Published private(set) var turnArrow: [Vec2] = []

    let dataset: BuildingDataset
    let destination: Room
    /// Every public room in the building (all floors): start rooms can be on any floor.
    let floorRooms: [Room]
    let scanner = SignScanner()

    private let graph: NavigationGraph
    private var legs: [RouteLeg] = []
    private var legIndex = 0
    private var follower: RouteFollower?
    private var tracker: ARRouteTracker?
    private var steps = StepDetector()
    private var yawTurns = YawTurnDetector()
    private var matcher: RoomSignMatcher
    private let motion = CMMotionManager()
    private let altimeter = CMAltimeter()
    private let arSession = ARSession()
    private var arRunning = false
    /// ARKit is currently driving progress (tracking normal).
    private var arActive = false
    /// Progress (metres) when ARKit tracking was lost; steps fill in until it returns.
    private var lostAtAlong: Double?
    private var stairsBaseAltitude: Double?
    private var startInstruction: String?
    private var lastUIUpdate = Date.distantPast
    private var toastToken = UUID()

    /// Average adult stride, only used while ARKit tracking is unavailable.
    private let strideMeters = 0.7
    private let turnArrowRange = 25.0
    /// One storey is ~3 m; count the floor change once the barometer has moved this far.
    private let stairsAltitudeThreshold = 2.2

    var destinationTitle: String { "\(destination.roomNumber) · \(destination.displayName)" }
    private var currentLeg: RouteLeg? { legs.indices.contains(legIndex) ? legs[legIndex] : nil }

    init(dataset: BuildingDataset, destination: Room) {
        self.dataset = dataset
        self.destination = destination
        self.floorRooms = dataset.publicRooms
        self.graph = NavigationGraph(dataset: dataset, allFloors: RoutingPolicy(allowCrossFloor: true))
        self.matcher = RoomSignMatcher(roomNumbers: dataset.publicRooms.map(\.roomNumber))
        super.init()
        showFloor(destination.floorId)
        destinationPosition = graph.position(of: destination.doorwayNodeId)
        arSession.delegate = self
        scanner.onText = { [weak self] strings in MainActor.assumeIsolated { self?.handleOCR(strings) } }
    }

    // MARK: Lifecycle

    func start() {
        if phase == .scanning { scanner.start() }
        #if targetEnvironment(simulator)
        // No camera/motion sensors in the simulator: auto-walk the route so the map can be previewed.
        demoTimer?.invalidate()
        demoTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.demoStep() }
        }
        return
        #endif
        if phase == .navigating { startAR() }
        guard !motion.isDeviceMotionActive else { return }
        guard motion.isDeviceMotionAvailable else {
            unavailableMessage = "This device has no motion sensors."
            return
        }
        motion.deviceMotionUpdateInterval = 1.0 / 50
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
        altimeter.stopRelativeAltitudeUpdates()
        scanner.stop()
        stopAR()
    }

    // MARK: User actions

    func rescan() {
        stopAR()
        matcher.reset()
        lastReadText = ""
        phase = .scanning
        scanner.start()
    }

    func cancelRescan() {
        guard follower != nil else { return }
        scanner.stop()
        phase = .navigating
        startAR()
    }

    /// Manual start / "I'm at room X": the route restarts from that room.
    func setStart(_ room: Room) { begin(at: room, note: "Starting at room \(room.roomNumber)") }

    /// "I'm on Floor N" in the stairwell (also triggered automatically by the barometer).
    func finishStairs() {
        guard case .stairs = phase else { return }
        altimeter.stopRelativeAltitudeUpdates()
        stairsBaseAltitude = nil
        startLeg(legIndex + 1, note: "Welcome to \(floorName(currentLegFloor(offset: 1)))")
    }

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
        legs = RouteLegs.split(route, graph: graph)
        guard !legs.isEmpty else { showToast("No route from room \(room.roomNumber)"); return }
        startRoom = room
        scanner.stop()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        startLeg(0, note: note)
        if let f = follower, let text = Self.startText(follower: f, room: room) { startInstruction = text; refresh(smooth: false) }
    }

    private func startLeg(_ index: Int, note: String) {
        guard legs.indices.contains(index) else { return }
        legIndex = index
        let leg = legs[index]
        let f = RouteFollower(route: leg.route)
        follower = f
        tracker = ARRouteTracker(route: leg.route)
        lostAtAlong = nil
        showFloor(leg.floorId)
        plannedRoutePositions = leg.route.positions
        destinationPosition = leg.route.positions.last
        userMapHeading = f.heading
        startInstruction = index == 0 ? nil : "Leave the stairwell and follow the red line"
        legLabel = legs.count > 1
            ? legs.map { floorName($0.floorId) }.enumerated().map { $0.offset == index ? "[\($0.element)]" : $0.element }.joined(separator: " → ")
            : nil
        steps.reset()
        yawTurns.reset()
        phase = .navigating
        startAR()
        showToast(note)
        refresh(smooth: false)
    }

    private func showFloor(_ floorId: EntityID) {
        floor = dataset.floor(floorId)
        hallwaySegments = graph.edges.values.compactMap { e in
            guard let a = graph.nodes[e.fromNodeId], let b = graph.nodes[e.toNodeId],
                  a.floorId == floorId, b.floorId == floorId else { return nil }
            return [a.position, b.position]
        }
    }

    private func currentLegFloor(offset: Int = 0) -> EntityID? {
        let i = legIndex + offset
        return legs.indices.contains(i) ? legs[i].floorId : nil
    }

    private func floorName(_ id: EntityID?) -> String {
        guard let id, let f = dataset.floor(id) else { return "the next floor" }
        return "Floor \(f.floorNumber)"
    }

    // MARK: ARKit (distance + direction along the route)

    private func startAR() {
        #if !targetEnvironment(simulator)
        guard !arRunning, ARWorldTrackingConfiguration.isSupported else { return }
        let config = ARWorldTrackingConfiguration()
        config.planeDetection = []
        arSession.run(config, options: [.resetTracking])
        arRunning = true
        arActive = false
        #endif
    }

    private func stopAR() {
        guard arRunning else { return }
        arSession.pause()
        arRunning = false
        arActive = false
    }

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let t = frame.camera.transform
        let normal: Bool = { if case .normal = frame.camera.trackingState { return true }; return false }()
        let p = Vec2(Double(t.columns.3.x), -Double(t.columns.3.z))
        MainActor.assumeIsolated { self.handleAR(position: p, trackingNormal: normal) }
    }

    nonisolated func sessionWasInterrupted(_ session: ARSession) {
        MainActor.assumeIsolated { self.arLost() }
    }

    private func handleAR(position p: Vec2, trackingNormal: Bool) {
        guard phase == .navigating, var tr = tracker, var f = follower else { return }
        guard trackingNormal else { arLost(); return }
        if let lost = lostAtAlong {
            // Back from a tracking gap: steps may have moved us on; re-anchor there (or keep the AR frame).
            if abs(f.alongMeters - lost) > 1 { tr.reset(toAlong: f.alongMeters) } else { tr.trackingInterrupted() }
            lostAtAlong = nil
        } else if !arActive, f.alongMeters > 0.5 {
            // ARKit just came up after steps carried us a little way: start it from there, not from 0.
            tr.reset(toAlong: f.alongMeters)
        }
        tr.update(arPosition: p)
        tracker = tr
        arActive = true
        f.setProgress(tr.alongMeters)
        follower = f
        let now = Date()
        if now.timeIntervalSince(lastUIUpdate) >= 1.0 / 20 {
            lastUIUpdate = now
            refresh(smooth: true)
        }
    }

    private func arLost() {
        guard arActive || lostAtAlong == nil else { return }
        arActive = false
        if lostAtAlong == nil, let f = follower { lostAtAlong = f.alongMeters }
        tracker?.trackingInterrupted()
    }

    // MARK: Motion (50 Hz): step/gyro fallback while ARKit is unavailable

    private func handle(_ m: CMDeviceMotion) {
        guard phase == .navigating, var f = follower else { return }
        let g = m.gravity, a = m.userAcceleration
        let gLen = (g.x * g.x + g.y * g.y + g.z * g.z).squareRoot()
        let isStep = gLen > 0.5 && steps.add(verticalAcceleration: -(a.x * g.x + a.y * g.y + a.z * g.z) / gLen, time: m.timestamp)
        let turn = yawTurns.add(yaw: m.attitude.yaw, time: m.timestamp)
        guard !arActive else { return }
        var changed = false
        if isStep { f.step(strideMeters: strideMeters); changed = true }
        if let turn, f.stepCount >= 4, f.turnDetected(angle: turn) != nil {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            changed = true
        }
        follower = f
        if changed { refresh(smooth: true) }
    }

    // MARK: Stairs

    private func enterStairs() {
        guard let leg = currentLeg, leg.exitsViaStairs, let next = leg.nextFloorId,
              let from = dataset.floor(leg.floorId), let to = dataset.floor(next) else { return }
        stopAR()
        let goingDown = to.floorNumber < from.floorNumber
        phase = .stairs(toFloor: "Floor \(to.floorNumber)", goingDown: goingDown)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        turnArrow = []
        #if targetEnvironment(simulator)
        stairsDemoTicks = 4
        #else
        guard CMAltimeter.isRelativeAltitudeAvailable() else { return }
        stairsBaseAltitude = nil
        altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, _ in
            guard let data else { return }
            MainActor.assumeIsolated { self?.handleAltitude(data.relativeAltitude.doubleValue, goingDown: goingDown) }
        }
        #endif
    }

    private func handleAltitude(_ meters: Double, goingDown: Bool) {
        guard case .stairs = phase else { return }
        guard let base = stairsBaseAltitude else { stairsBaseAltitude = meters; return }
        let change = meters - base
        if (goingDown && change <= -stairsAltitudeThreshold) || (!goingDown && change >= stairsAltitudeThreshold) {
            finishStairs()
        }
    }

    #if targetEnvironment(simulator)
    private var demoTimer: Timer?
    private var stairsDemoTicks = 0
    /// Simulator only: one step per tick, a "gyro turn" at each corner, and a short stairs pause.
    private func demoStep() {
        if case .stairs = phase {
            stairsDemoTicks -= 1
            if stairsDemoTicks <= 0 { finishStairs() }
            return
        }
        guard phase == .navigating, var f = follower else { return }
        f.step(strideMeters: strideMeters)
        if let t = f.nextTurn, f.alongMeters >= t.alongMeters - 0.3 { f.turnDetected(angle: t.angle) }
        follower = f
        refresh(smooth: true)
    }
    #endif

    // MARK: Publishing

    private func refresh(smooth: Bool) {
        guard let f = follower, let leg = currentLeg else { return }
        userMapPosition = f.position
        if f.hasArrived {
            if leg.exitsViaStairs {
                if phase == .navigating { enterStairs() }
                remainingMeters = Int(remainingTotal(f).rounded())
                routePositions = []
                return
            }
            if phase != .arrived {
                phase = .arrived
                stopAR()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
            remainingMeters = 0
            turnArrow = []
            routePositions = []
            return
        }
        remainingMeters = Int(remainingTotal(f).rounded())
        routePositions = f.remainingPolyline()
        let target = f.heading
        if smooth, let cur = userMapHeading {
            userMapHeading = normalizeAngle(cur + normalizeAngle(target - cur) * 0.15)
        } else {
            userMapHeading = target
        }

        if f.alongMeters >= 2.5 { startInstruction = nil }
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
        } else if leg.exitsViaStairs {
            maneuverKind = .arrive
            maneuverDistance = Int(f.remainingMeters.rounded())
            maneuverText = "Stairs to \(floorName(leg.nextFloorId)) ahead"
            turnArrow = []
        } else {
            maneuverKind = .arrive
            maneuverDistance = Int(f.remainingMeters.rounded())
            maneuverText = "\(destination.roomNumber) is ahead"
            turnArrow = []
        }
        let source: String
        if arActive, let tr = tracker { source = tr.isAligned ? (tr.movingBackward ? "AR ◀︎" : "AR ✓") : "AR aligning" }
        else { source = "steps \(f.stepCount)" }
        debugText = String(format: "%@ · %.1f / %.0f m · stride ×%.2f", source, f.alongMeters, f.totalMeters, f.strideScale)
    }

    /// Remaining distance over this and all later legs (stairs count as their edge weight).
    private func remainingTotal(_ f: RouteFollower) -> Double {
        let later = legs.dropFirst(legIndex + 1).reduce(0) { $0 + $1.route.distanceMeters }
        return f.remainingMeters + later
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

    private static func arrowPolyline(_ f: RouteFollower, at t: RouteTurn) -> [Vec2] {
        let before = f.point(at: max(0, t.alongMeters - 4))
        let after = f.point(at: min(f.totalMeters, t.alongMeters + 4))
        return [before, f.point(at: t.alongMeters), after]
    }

    private static func startText(follower f: RouteFollower, room: Room) -> String? {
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

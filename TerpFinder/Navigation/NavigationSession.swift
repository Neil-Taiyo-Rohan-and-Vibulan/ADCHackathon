import ARKit
import AVFoundation
import RealityKit
import Vision
import Combine
import UIKit
import TerpFinderCore

/// Owns the AR session for turn-by-turn navigation: sign scan (OCR) -> confirm pose -> calibrate ->
/// route arrows. Frames are never stored or uploaded; only the pixel buffer for the in-flight OCR
/// request and the camera transform are copied out of each ARFrame.
@MainActor
final class NavigationSession: NSObject, ObservableObject, ARSessionDelegate {
    enum Phase: Equatable {
        case scanning
        case confirming(checkpointId: EntityID)
        case navigating
        case arrived
        case needsRescan
    }

    // MARK: Published UI state
    @Published private(set) var phase: Phase = .scanning
    /// Tracking is not `.normal` (arrows hidden, distances replaced by a warning).
    @Published private(set) var trackingLimited = false
    @Published private(set) var floatingArrows = false
    @Published private(set) var offRoute = false
    @Published private(set) var cameraDenied = false
    @Published var message: String?
    @Published private(set) var ambiguousCheckpoints: [Checkpoint] = []
    @Published private(set) var maneuverText = ""
    @Published private(set) var remainingText = ""
    enum CalibrationMethod: Equatable { case wall, walkPending, walkAligned }
    @Published private(set) var calibrationMethod: CalibrationMethod = .wall
    @Published private(set) var findingWall = false
    @Published private(set) var toast: String?
    /// Active "glance at this sign" prompt (nil when none).
    @Published private(set) var checkpointPrompt: RouteCheckpoint?
    /// Latest OCR text while scanning, and a room-number-like token that matches no checkpoint.
    @Published private(set) var lastOCRText = ""
    @Published private(set) var unknownRoomToken: String?
    /// Radians, positive = turn left; smoothed along the shortest angle.
    @Published private(set) var displayedBearing = 0.0
    @Published private(set) var isFacingTarget = false
    @Published private(set) var remainingMeters = 0

    let dataset: BuildingDataset
    let destination: Room
    let checkpoints: [Checkpoint]

    /// Changes on every session (re)run; async results and calibrations from older sessions are dropped.
    private(set) var sessionId = UUID()
    private var scanAttemptId = UUID()
    weak var arView: ARView?

    private var calibration: Calibration?
    private var route: NavigationRoute?
    private var lastSegment = 0
    private var tracker = SignObservationTracker()
    private var turnDetector = TurnDetector()
    /// Most recent trusted map/AR correspondence (sign or snapped turn).
    private var anchor: (map: Vec2, ar: Vec2)?
    private var routeCheckpoints: [RouteCheckpoint] = []
    private var usedCheckpointIds: Set<EntityID> = []

    private struct WallAttempt { let checkpoint: Checkpoint; let since: Date }
    private var wallAttempt: WallAttempt?
    private var lastSign: (checkpoint: Checkpoint, signAR: Vec2, sessionId: UUID)?
    private var walkStart: Vec2?
    private var walkLast: Vec2?
    private var walkPath = 0.0
    private var targetBearing = 0.0
    private var toastToken = UUID()
    private let haptic = UIImpactFeedbackGenerator(style: .medium)

    private var ocrInFlight = false
    private var lastOCR = Date.distantPast
    private let scanOCRInterval: TimeInterval = 1.0 / 3.0
    private let navOCRInterval: TimeInterval = 1.0
    private let promptOCRInterval: TimeInterval = 1.0 / 3.0
    private let ocrQueue = DispatchQueue(label: "terpfinder.nav.ocr", qos: .userInitiated)

    private var lastNavUpdate = Date.distantPast
    private let navInterval: TimeInterval = 1.0 / 15.0
    private var limitedSince: Date?
    private var offRouteSince: Date?
    private var interrupted = false

    private var arrowAnchor: AnchorEntity?
    private var arrows: [ModelEntity] = []
    private static let poolSize = 7
    private var lastArrowAlong: Double?
    private var lastArrowCount = -1
    private var lastArrowFloating = false

    var destinationTitle: String { "\(destination.roomNumber) · \(destination.displayName)" }
    var confirmingCheckpoint: Checkpoint? {
        if case .confirming(let id) = phase { return checkpoints.first { $0.id == id } }
        return nil
    }

    init(dataset: BuildingDataset, destination: Room) {
        self.dataset = dataset
        self.destination = destination
        self.checkpoints = dataset.activeCheckpoints(floorId: destination.floorId)
        super.init()
        cameraDenied = AVCaptureDevice.authorizationStatus(for: .video) == .denied
    }

    // MARK: Lifecycle

    func attach(_ view: ARView) {
        arView = view
        view.session.delegate = self
        guard !cameraDenied else { return }
        runSession()
    }

    func stop() { arView?.session.pause() }

    private func runSession() {
        guard let view = arView else { return }
        guard ARWorldTrackingConfiguration.isSupported else { message = "World tracking is not supported on this device"; return }
        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal, .vertical]
        sessionId = UUID()
        interrupted = false
        view.session.run(config, options: [.resetTracking, .removeExistingAnchors])
    }

    // MARK: User actions

    /// Back to scanning. Clears calibration, arrows and tracker; keeps the destination.
    func rescan() {
        let needsReset = phase == .needsRescan || interrupted
        invalidateNavigation()
        if needsReset { runSession() }
        beginScanning()
    }

    func chooseCheckpoint(_ cp: Checkpoint) {
        guard phase == .scanning else { return }
        scanAttemptId = UUID()
        ambiguousCheckpoints = []
        message = nil
        phase = .confirming(checkpointId: cp.id)
    }

    func cancelConfirming() { beginScanning() }

    private func beginScanning() {
        wallAttempt = nil; findingWall = false
        scanAttemptId = UUID()
        tracker.reset()
        turnDetector.reset()
        ambiguousCheckpoints = []
        lastOCRText = ""; unknownRoomToken = nil
        message = nil
        phase = .scanning
    }

    /// Reads the current frame at tap time (never a stale pose) and calibrates from the sign's wall.
    func confirmFacing() {
        guard let cp = confirmingCheckpoint, wallAttempt == nil, let frame = arView?.session.currentFrame else { return }
        guard case .normal = frame.camera.trackingState else { message = "Tracking limited — hold still and try again"; return }
        message = nil
        if let hit = wallHit(cameraTransform: frame.camera.transform) {
            applyWall(cp, hit: hit)
        } else {
            wallAttempt = WallAttempt(checkpoint: cp, since: Date())
            findingWall = true
        }
    }

    /// Centre raycast against estimated vertical planes. Returns the sign's AR position and the wall normal heading.
    private func wallHit(cameraTransform t: simd_float4x4) -> (signAR: Vec2, normalHeading: Double)? {
        guard let view = arView else { return nil }
        let centre = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        let camPos = SIMD3<Float>(t.columns.3.x, t.columns.3.y, t.columns.3.z)
        for r in view.raycast(from: centre, allowing: .estimatedPlane, alignment: .vertical) {
            let h = r.worldTransform.columns.3
            let hit = SIMD3<Float>(h.x, h.y, h.z)
            let dist = simd_distance(hit, camPos)
            guard dist >= 0.3, dist <= 6 else { continue }
            let axis = (r.anchor as? ARPlaneAnchor)?.transform.columns.1 ?? r.worldTransform.columns.1
            var n = SIMD3<Float>(axis.x, axis.y, axis.z)
            let len = simd_length(n)
            guard len > 1e-6 else { continue }
            n /= len
            guard abs(n.y) < 0.35 else { continue }
            if simd_dot(n, camPos - hit) < 0 { n = -n }
            let heading = ARProjection.horizontal(worldX: Double(n.x), worldZ: Double(n.z)).heading
            let signAR = ARProjection.horizontal(worldX: Double(hit.x), worldZ: Double(hit.z))
            guard heading.isFinite, signAR.isFinite else { continue }
            return (signAR, heading)
        }
        return nil
    }

    private func applyWall(_ cp: Checkpoint, hit: (signAR: Vec2, normalHeading: Double)) {
        wallAttempt = nil; findingWall = false
        do {
            let cal = try Calibration.fromWall(cp, signARPosition: hit.signAR, wallNormalARHeading: hit.normalHeading,
                                               arSessionId: sessionId, scale: calibration?.scale ?? 1)
            usedCheckpointIds = []
            try startNavigation(cp, cal, method: .wall)
            anchor = (cp.signPosition, hit.signAR)
            lastSign = (cp, hit.signAR, sessionId)
        } catch { routeFailed(error) }
    }

    /// No wall found in time: camera position and heading, then walk-to-align.
    private func applyFallback(_ cp: Checkpoint) {
        wallAttempt = nil; findingWall = false
        guard let frame = arView?.session.currentFrame, case .normal = frame.camera.trackingState else {
            beginScanning(); message = "Tracking limited — hold still and try again"; return
        }
        let t = frame.camera.transform
        let position = ARProjection.horizontal(worldX: Double(t.columns.3.x), worldZ: Double(t.columns.3.z))
        let f = -t.columns.2
        guard let heading = ARProjection.horizontalHeading(forwardX: Double(f.x), forwardY: Double(f.y), forwardZ: Double(f.z)) else {
            beginScanning(); message = "Hold the phone upright"; return
        }
        do {
            let cal = try Calibration.fromCheckpoint(cp, cameraARPosition: position, cameraARHeading: heading, arSessionId: sessionId)
            usedCheckpointIds = []
            try startNavigation(cp, cal, method: .walkPending)
            walkStart = position; walkLast = position; walkPath = 0
        } catch { routeFailed(error) }
    }

    private func startNavigation(_ cp: Checkpoint, _ cal: Calibration, method: CalibrationMethod) throws {
        let r = try NavigationPlanner.route(in: dataset, from: cp, to: destination)
        calibration = cal
        route = r
        routeCheckpoints = RouteCheckpoints.along(r, checkpoints: dataset.activeCheckpoints(floorId: destination.floorId))
        checkpointPrompt = nil
        anchor = nil
        turnDetector.reset()
        calibrationMethod = method
        walkStart = nil; walkLast = nil; walkPath = 0
        lastSegment = 0
        lastArrowAlong = nil; lastArrowCount = -1
        limitedSince = nil; offRouteSince = nil; offRoute = false
        message = nil
        tracker.reset()
        if r.nodeIds.count <= 1 {
            phase = .arrived; setArrowsVisible(false)
        } else {
            phase = .navigating
            lastNavUpdate = .distantPast
        }
    }

    private func routeFailed(_ error: Error) {
        calibration = nil; route = nil; routeCheckpoints = []; checkpointPrompt = nil
        beginScanning()
        message = "Couldn't plan a route from that sign (\(error)). Try another sign."
    }

    private func showToast(_ text: String) {
        let token = UUID()
        toastToken = token; toast = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if self?.toastToken == token { self?.toast = nil }
        }
    }

    /// Automatic re-check when OCR confirms a different sign while navigating.
    private func recheck(at cp: Checkpoint) {
        tracker.reset()
        guard let frame = arView?.session.currentFrame, case .normal = frame.camera.trackingState,
              let hit = wallHit(cameraTransform: frame.camera.transform) else { return }
        let cal: Calibration
        do {
            if let last = lastSign, last.sessionId == sessionId, last.signAR.distance(to: hit.signAR) >= 3,
               let two = try? Calibration.fromTwoSigns(first: (last.checkpoint, last.signAR), second: (cp, hit.signAR), arSessionId: sessionId) {
                cal = two
            } else {
                cal = try Calibration.fromWall(cp, signARPosition: hit.signAR, wallNormalARHeading: hit.normalHeading,
                                               arSessionId: sessionId, scale: calibration?.scale ?? 1)
            }
            try startNavigation(cp, cal, method: .wall)
        } catch { return }
        lastSign = (cp, hit.signAR, sessionId)
        anchor = (cp.signPosition, hit.signAR)
        usedCheckpointIds.insert(cp.id)
        checkpointPrompt = nil
        if phase == .navigating { showToast("Position updated from sign \(cp.signText)") }
    }

    private func updateWalk(camH: Vec2, route: NavigationRoute, cal: Calibration, segment: Int) {
        guard calibrationMethod == .walkPending, let start = walkStart else { return }
        if let last = walkLast { walkPath += camH.distance(to: last) }
        walkLast = camH
        let disp = camH.distance(to: start)
        guard disp >= 3, walkPath > 0, disp / walkPath > 0.85 else { return }
        let pts = route.positions
        guard segment + 1 < pts.count, let cp = checkpoints.first(where: { $0.id == cal.checkpointId }) else { return }
        let dir = (pts[segment + 1] - pts[segment]).heading
        if let refined = cal.refinedByWalk(arStart: start, arEnd: camH, mapDirection: dir, pivotMap: cp.signPosition) {
            calibration = refined
            calibrationMethod = .walkAligned
            walkStart = nil; walkLast = nil; walkPath = 0
            lastArrowAlong = nil; lastArrowCount = -1
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            showToast("Direction aligned")
        } else {
            walkStart = camH; walkLast = camH; walkPath = 0
        }
    }

    // MARK: ARSessionDelegate (delegateQueue is nil: main queue)

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        // Copy out only what we need; never retain the ARFrame.
        let pixelBuffer = frame.capturedImage
        let transform = frame.camera.transform
        let tracking = frame.camera.trackingState
        let camY = transform.columns.3.y
        let screenUp = frame.camera.viewMatrix(for: .portrait).inverse.columns.1
        let floorY = frame.anchors.compactMap { $0 as? ARPlaneAnchor }
            .filter { $0.alignment == .horizontal && $0.transform.columns.3.y < camY - 0.5 }
            .map { $0.transform.columns.3.y }.max()
        MainActor.assumeIsolated {
            self.handle(transform: transform, screenUp: screenUp, tracking: tracking, floorY: floorY)
            self.maybeRunOCR(pixelBuffer)
        }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        let msg = error.localizedDescription
        MainActor.assumeIsolated {
            self.interrupted = true
            self.loseLocalization("Session failed: \(msg)")
        }
    }

    nonisolated func sessionWasInterrupted(_ session: ARSession) {
        MainActor.assumeIsolated {
            self.interrupted = true
            self.loseLocalization(nil)
        }
    }

    nonisolated func sessionInterruptionEnded(_ session: ARSession) {
        // Pose continuity is not guaranteed after an interruption: stay in needsRescan/scanning;
        // the next rescan() re-runs the session with a fresh id.
    }

    // MARK: Per-frame handling

    private func handle(transform: simd_float4x4, screenUp: SIMD4<Float>, tracking: ARCamera.TrackingState, floorY: Float?) {
        let isNormal: Bool = { if case .normal = tracking { return true }; return false }()
        let now = Date()
        trackingLimited = !isNormal

        if case .confirming = phase, let attempt = wallAttempt {
            guard isNormal else {
                if now.timeIntervalSince(attempt.since) > 2 { beginScanning(); message = "Tracking limited — hold still and try again" }
                return
            }
            if let hit = wallHit(cameraTransform: transform) { applyWall(attempt.checkpoint, hit: hit) }
            else if now.timeIntervalSince(attempt.since) > 2 { applyFallback(attempt.checkpoint) }
            return
        }

        guard phase == .navigating else { return }
        guard let cal0 = calibration, let route, cal0.isValid(for: sessionId) else {
            loseLocalization(nil); return
        }
        guard isNormal else {
            setArrowsVisible(false)
            offRouteSince = nil; offRoute = false
            if limitedSince == nil { limitedSince = now }
            if let s = limitedSince, now.timeIntervalSince(s) > 5 { loseLocalization(nil) }
            return
        }
        limitedSince = nil
        guard now.timeIntervalSince(lastNavUpdate) >= navInterval else { return }
        lastNavUpdate = now

        let camH = ARProjection.horizontal(worldX: Double(transform.columns.3.x), worldZ: Double(transform.columns.3.z))
        var cal = cal0
        var mapPos = cal.toMap(camH)
        guard var progress = RouteProgress.compute(route: route, position: mapPos, minSegment: lastSegment) else { return }
        lastSegment = progress.segmentIndex

        if let ev = turnDetector.add(camH),
           let i = cal.matchTurn(ev, route: route, alongMeters: progress.alongRouteMeters),
           i + 1 < route.positions.count {
            let after = (route.positions[i + 1] - route.positions[i]).heading
            let fixed = cal.corrected(byTurn: ev, atVertex: route.positions[i], mapHeadingAfter: after, anchor: anchor)
            calibration = fixed
            cal = fixed
            anchor = (route.positions[i], ev.arPoint)
            lastSegment = i
            lastArrowAlong = nil; lastArrowCount = -1
            mapPos = cal.toMap(camH)
            if let p = RouteProgress.compute(route: route, position: mapPos, minSegment: i) {
                progress = p; lastSegment = p.segmentIndex
            }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showToast("Turn detected — directions updated")
        }
        updatePrompt(along: progress.alongRouteMeters)

        if ArrivalPolicy.hasArrived(progress) {
            phase = .arrived
            setArrowsVisible(false)
            return
        }

        updateWalk(camH: camH, route: route, cal: cal, segment: progress.segmentIndex)
        let cal2 = calibration ?? cal
        updateGuidance(route: route, progress: progress, cal: cal2, transform: transform, screenUp: screenUp, mapPos: mapPos)

        maneuverText = Self.describe(progress.nextManeuver, distance: progress.distanceToNextManeuverMeters)
        remainingText = String(format: "%.0f m remaining", progress.remainingMeters)
        remainingMeters = Int(progress.remainingMeters.rounded())

        if progress.crossTrackMeters > 4 {
            if offRouteSince == nil { offRouteSince = now }
            offRoute = now.timeIntervalSince(offRouteSince ?? now) > 3
        } else {
            offRouteSince = nil; offRoute = false
        }

        let placements = ArrowLayout.arrows(route: route, alongMeters: progress.alongRouteMeters)
        updateArrows(placements, along: progress.alongRouteMeters, calibration: cal2, camY: transform.columns.3.y, floorY: floorY)
    }

    private func updatePrompt(along: Double) {
        for rc in routeCheckpoints where !usedCheckpointIds.contains(rc.checkpoint.id) && along > rc.alongMeters + 4 {
            usedCheckpointIds.insert(rc.checkpoint.id)
            if checkpointPrompt?.checkpoint.id == rc.checkpoint.id { checkpointPrompt = nil }
        }
        if checkpointPrompt != nil { return }
        checkpointPrompt = routeCheckpoints.first {
            !usedCheckpointIds.contains($0.checkpoint.id) && along >= $0.alongMeters - 6 && along <= $0.alongMeters + 2
        }
    }

    private func updateGuidance(route: NavigationRoute, progress: RouteProgress, cal: Calibration,
                                transform t: simd_float4x4, screenUp u: SIMD4<Float>, mapPos: Vec2) {
        let f = -t.columns.2
        guard let pointing = ARProjection.pointingHeading(forward: (Double(f.x), Double(f.y), Double(f.z)),
                                                          screenUp: (Double(u.x), Double(u.y), Double(u.z))) else { return }
        let heading = cal.transform.mapHeading(fromAR: pointing)
        guard let g = Guidance.compute(route: route, progress: progress, userMapPosition: mapPos, userMapHeading: heading) else { return }
        targetBearing = g.relativeBearing
        displayedBearing = normalizeAngle(displayedBearing + normalizeAngle(targetBearing - displayedBearing) * 0.25)
        if g.isFacingTarget && !isFacingTarget { haptic.impactOccurred() }
        isFacingTarget = g.isFacingTarget
    }

    /// Drops calibration and arrows; the destination is kept.
    private func loseLocalization(_ note: String?) {
        switch phase {
        case .navigating, .confirming:
            invalidateNavigation()
            phase = .needsRescan
            message = note
        case .scanning:
            if let note { message = note }
        case .arrived, .needsRescan:
            break
        }
    }

    private func invalidateNavigation() {
        calibration = nil; route = nil; lastSegment = 0
        wallAttempt = nil; findingWall = false
        walkStart = nil; walkLast = nil; walkPath = 0
        isFacingTarget = false
        limitedSince = nil; offRouteSince = nil; offRoute = false
        lastArrowAlong = nil; lastArrowCount = -1
        tracker.reset()
        turnDetector.reset(); anchor = nil
        routeCheckpoints = []; checkpointPrompt = nil; usedCheckpointIds = []
        maneuverText = ""; remainingText = ""
        setArrowsVisible(false)
    }

    // MARK: OCR (~3 fps, one request in flight, central ROI, portrait orientation)

    private func maybeRunOCR(_ buffer: CVPixelBuffer) {
        guard phase == .scanning || phase == .navigating, !cameraDenied, !ocrInFlight,
              Date().timeIntervalSince(lastOCR) >= (phase == .scanning ? scanOCRInterval : (checkpointPrompt != nil ? promptOCRInterval : navOCRInterval)) else { return }
        ocrInFlight = true; lastOCR = Date()
        let sid = sessionId, attempt = scanAttemptId
        ocrQueue.async {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.regionOfInterest = CGRect(x: 0.2, y: 0.25, width: 0.6, height: 0.5)
            let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .right)
            try? handler.perform([request])
            let strings = (request.results ?? []).compactMap { $0.topCandidates(1).first }
                .filter { $0.confidence >= 0.5 }.map(\.string)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.ocrFinished(strings, sessionId: sid, attempt: attempt) }
            }
        }
    }

    private func ocrFinished(_ strings: [String], sessionId sid: UUID, attempt: UUID) {
        ocrInFlight = false
        guard sid == sessionId, attempt == scanAttemptId, phase == .scanning || phase == .navigating else { return } // stale
        let ids = Array(Set(strings.flatMap { SignText.candidates(observed: $0, checkpoints: checkpoints).map(\.id) }))
        if phase == .scanning {
            lastOCRText = strings.joined(separator: " ")
            unknownRoomToken = ids.isEmpty ? Self.roomToken(in: strings, knownSigns: checkpoints.map(\.signText)) : nil
        }
        switch tracker.add(candidateIds: ids, at: Date()) {
        case .pending: break
        case .confirmed(let id) where phase == .navigating:
            if id != calibration?.checkpointId, let cp = checkpoints.first(where: { $0.id == id }) { recheck(at: cp) }
        case .ambiguous where phase == .navigating: break
        case .confirmed(let id):
            if let cp = checkpoints.first(where: { $0.id == id }) { chooseCheckpoint(cp) }
        case .ambiguous(let ids):
            ambiguousCheckpoints = checkpoints.filter { ids.contains($0.id) }
        }
    }

    // MARK: Arrows (one anchor, pool of reused entities)

    private func ensureArrows() -> Bool {
        if arrowAnchor != nil { return true }
        guard let view = arView else { return false }
        let anchor = AnchorEntity(world: .zero)
        let parts = Self.makeArrowParts()
        arrows = (0..<Self.poolSize).map { _ in
            let a = Self.makeArrow(parts); a.isEnabled = false; anchor.addChild(a); return a
        }
        view.scene.addAnchor(anchor)
        arrowAnchor = anchor
        return true
    }

    private func setArrowsVisible(_ visible: Bool) {
        if visible { arrowAnchor?.isEnabled = true } else {
            arrowAnchor?.isEnabled = false
            lastArrowAlong = nil; lastArrowCount = -1
        }
    }

    private func updateArrows(_ placements: [ArrowPlacement], along: Double, calibration cal: Calibration,
                              camY: Float, floorY: Float?) {
        guard ensureArrows() else { return }
        let floating = floorY == nil
        floatingArrows = floating
        arrowAnchor?.isEnabled = true
        let list = Array(placements.prefix(Self.poolSize))
        if let last = lastArrowAlong, abs(along - last) <= 0.25, list.count == lastArrowCount, floating == lastArrowFloating { return }
        lastArrowAlong = along; lastArrowCount = list.count; lastArrowFloating = floating
        let y = (floorY ?? (camY - 1.4)) + 0.05
        for (i, arrow) in arrows.enumerated() {
            guard i < list.count else { arrow.isEnabled = false; continue }
            let p = list[i]
            let w = ARProjection.world(fromHorizontal: cal.toAR(p.position))
            arrow.position = SIMD3(Float(w.x), y, Float(w.z))
            // Arrow points along its local -Z, same convention as ProbeSession.
            arrow.orientation = simd_quatf(angle: Float(cal.transform.arHeading(fromMap: p.headingRadians) - .pi / 2), axis: [0, 1, 0])
            arrow.isEnabled = true
        }
    }

    private static func makeArrowParts() -> (MeshResource, SimpleMaterial) {
        (MeshResource.generateBox(size: [0.06, 0.02, 0.45], cornerRadius: 0.01),
         SimpleMaterial(color: UIColor(red: 0.89, green: 0.10, blue: 0.22, alpha: 0.9), isMetallic: false))
    }

    /// Chevron pointing along local -Z (same mesh as ProbeSession).
    private static func makeArrow(_ parts: (MeshResource, SimpleMaterial)) -> ModelEntity {
        let root = ModelEntity()
        for sign: Float in [-1, 1] {
            let arm = ModelEntity(mesh: parts.0, materials: [parts.1])
            arm.orientation = simd_quatf(angle: sign * .pi / 4, axis: [0, 1, 0])
            arm.position = [sign * 0.14, 0, 0.14]
            root.addChild(arm)
        }
        return root
    }

    // MARK: Text

    /// First 3-5 character token of digits with an optional trailing letter that is not a known sign.
    private static func roomToken(in strings: [String], knownSigns: [String]) -> String? {
        let known = Set(knownSigns.map { $0.uppercased() })
        for s in strings {
            for raw in s.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                let t = String(raw).uppercased()
                guard (3...5).contains(t.count), !known.contains(t) else { continue }
                let body = t.last!.isLetter ? t.dropLast() : Substring(t)
                if body.count >= 3, body.allSatisfy({ $0.isASCII && $0.isNumber }) { return t }
            }
        }
        return nil
    }

    private static func describe(_ m: Maneuver?, distance: Double?) -> String {
        guard let m else { return "Continue straight" }
        let d = max(1, Int((distance ?? 0).rounded()))
        switch m.kind {
        case .depart, .straight: return "Continue straight"
        case .left: return "Turn left in \(d) m"
        case .slightLeft: return "Slight left in \(d) m"
        case .right: return "Turn right in \(d) m"
        case .slightRight: return "Slight right in \(d) m"
        case .uTurn: return "Make a U-turn in \(d) m"
        case .arrive: return "Arrive in \(d) m"
        }
    }
}

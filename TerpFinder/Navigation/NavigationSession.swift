import ARKit
import AVFoundation
import RealityKit
import Vision
import Combine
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

    private var ocrInFlight = false
    private var lastOCR = Date.distantPast
    private let ocrInterval: TimeInterval = 1.0 / 3.0
    private let ocrQueue = DispatchQueue(label: "terpfinder.nav.ocr", qos: .userInitiated)

    private var lastNavUpdate = Date.distantPast
    private let navInterval: TimeInterval = 0.1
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
        config.planeDetection = [.horizontal]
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
        scanAttemptId = UUID()
        tracker.reset()
        ambiguousCheckpoints = []
        message = nil
        phase = .scanning
    }

    /// Reads the current frame at tap time (never a stale pose) and calibrates from the checkpoint.
    func confirmFacing() {
        guard let cp = confirmingCheckpoint, let frame = arView?.session.currentFrame else { return }
        let t = frame.camera.transform
        let tracking = frame.camera.trackingState
        guard case .normal = tracking else { message = "Tracking limited — hold still and try again"; return }
        let position = ARProjection.horizontal(worldX: Double(t.columns.3.x), worldZ: Double(t.columns.3.z))
        let f = -t.columns.2
        guard let heading = ARProjection.horizontalHeading(forwardX: Double(f.x), forwardY: Double(f.y), forwardZ: Double(f.z)) else {
            message = "Hold the phone upright"; return
        }
        do {
            let cal = try Calibration.fromCheckpoint(cp, cameraARPosition: position, cameraARHeading: heading, arSessionId: sessionId)
            let r = try NavigationPlanner.route(in: dataset, from: cp, to: destination)
            calibration = cal
            route = r
            lastSegment = 0
            lastArrowAlong = nil; lastArrowCount = -1
            limitedSince = nil; offRouteSince = nil; offRoute = false
            message = nil
            if r.nodeIds.count <= 1 {
                phase = .arrived; setArrowsVisible(false)
            } else {
                phase = .navigating
                lastNavUpdate = .distantPast
            }
        } catch {
            calibration = nil; route = nil
            beginScanning()
            message = "Couldn't plan a route from that sign (\(error)). Try another sign."
        }
    }

    // MARK: ARSessionDelegate (delegateQueue is nil: main queue)

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        // Copy out only what we need; never retain the ARFrame.
        let pixelBuffer = frame.capturedImage
        let transform = frame.camera.transform
        let tracking = frame.camera.trackingState
        let camY = transform.columns.3.y
        let floorY = frame.anchors.compactMap { $0 as? ARPlaneAnchor }
            .filter { $0.alignment == .horizontal && $0.transform.columns.3.y < camY - 0.5 }
            .map { $0.transform.columns.3.y }.max()
        MainActor.assumeIsolated {
            self.handle(transform: transform, tracking: tracking, floorY: floorY)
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

    private func handle(transform: simd_float4x4, tracking: ARCamera.TrackingState, floorY: Float?) {
        let isNormal: Bool = { if case .normal = tracking { return true }; return false }()
        let now = Date()
        trackingLimited = !isNormal

        guard phase == .navigating else { return }
        guard let cal = calibration, let route, cal.isValid(for: sessionId) else {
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
        let mapPos = cal.transform.applyInverse(camH)
        guard let progress = RouteProgress.compute(route: route, position: mapPos, minSegment: lastSegment) else { return }
        lastSegment = progress.segmentIndex

        if ArrivalPolicy.hasArrived(progress) {
            phase = .arrived
            setArrowsVisible(false)
            return
        }

        maneuverText = Self.describe(progress.nextManeuver, distance: progress.distanceToNextManeuverMeters)
        remainingText = String(format: "%.0f m remaining", progress.remainingMeters)

        if progress.crossTrackMeters > 4 {
            if offRouteSince == nil { offRouteSince = now }
            offRoute = now.timeIntervalSince(offRouteSince ?? now) > 3
        } else {
            offRouteSince = nil; offRoute = false
        }

        let placements = ArrowLayout.arrows(route: route, alongMeters: progress.alongRouteMeters)
        updateArrows(placements, along: progress.alongRouteMeters, calibration: cal, camY: transform.columns.3.y, floorY: floorY)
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
        limitedSince = nil; offRouteSince = nil; offRoute = false
        lastArrowAlong = nil; lastArrowCount = -1
        tracker.reset()
        maneuverText = ""; remainingText = ""
        setArrowsVisible(false)
    }

    // MARK: OCR (~3 fps, one request in flight, central ROI, portrait orientation)

    private func maybeRunOCR(_ buffer: CVPixelBuffer) {
        guard phase == .scanning, !cameraDenied, !ocrInFlight, Date().timeIntervalSince(lastOCR) >= ocrInterval else { return }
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
        guard sid == sessionId, attempt == scanAttemptId, phase == .scanning else { return } // stale
        let ids = Array(Set(strings.flatMap { SignText.candidates(observed: $0, checkpoints: checkpoints).map(\.id) }))
        switch tracker.add(candidateIds: ids, at: Date()) {
        case .pending: break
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
            let w = ARProjection.world(fromHorizontal: cal.transform.apply(p.position))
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

import ARKit
import RealityKit
import Vision
import Combine
import TerpFinderCore

/// Phase 0 feasibility probe. One shared ARSession drives: tracking/mapping status, throttled OCR
/// on camera frames, a fixed set of reused arrow entities, and ARWorldMap save/restore with a
/// marker anchor used to validate relocalization. Nothing is uploaded or stored except a
/// world map the tester explicitly saves to the app's Documents folder.
@MainActor
final class ProbeSession: NSObject, ObservableObject, ARSessionDelegate {
    static let markerAnchorName = "terpfinder-probe-marker"
    static let relocalizeTimeout: TimeInterval = 15

    @Published var trackingText = "Not started"
    @Published var mappingText = "—"
    @Published var poseText = "—"
    @Published var ocrText = ""
    @Published var signDecision = "—"
    @Published var status = ""
    @Published var savedMapURL: URL?
    @Published var arrowsFloating = false

    /// Changes on every session (re)start; async results from older sessions are dropped.
    private(set) var sessionId = UUID()
    weak var arView: ARView?
    var checkpoints: [Checkpoint] = []

    private var ocrInFlight = false
    private var lastOCR = Date.distantPast
    private let ocrInterval: TimeInterval = 1.0 / 3.0
    private var tracker = SignObservationTracker()
    private var arrowAnchor: AnchorEntity?
    private var arrows: [ModelEntity] = []
    private var relocalizeStart: Date?
    private var markerSeen = false
    /// When tracking first became normal after loading a map (marker may arrive slightly later).
    private var trackingNormalAt: TimeInterval?
    private var lastTrackingState: ARCamera.TrackingState?
    private let ocrQueue = DispatchQueue(label: "terpfinder.ocr", qos: .userInitiated)

    var documentsMapURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("probe.worldmap")
    }

    func attach(_ view: ARView) {
        arView = view
        view.session.delegate = self
        if FileManager.default.fileExists(atPath: documentsMapURL.path) { savedMapURL = documentsMapURL }
        start(initialWorldMap: nil)
    }

    func start(initialWorldMap: ARWorldMap?) {
        guard let view = arView else { return }
        guard ARWorldTrackingConfiguration.isSupported else { status = "World tracking not supported on this device"; return }
        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal]
        config.initialWorldMap = initialWorldMap
        sessionId = UUID()
        tracker.reset(); markerSeen = false; trackingNormalAt = nil
        relocalizeStart = initialWorldMap == nil ? nil : Date()
        removeArrows()
        view.session.run(config, options: [.resetTracking, .removeExistingAnchors])
        status = initialWorldMap == nil ? "Session started" : "Relocalizing: look around the mapped area…"
    }

    func stop() { arView?.session.pause() }

    // MARK: ARSessionDelegate (delivered on main queue: delegateQueue is nil)

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        // Extract only what we need; never retain the ARFrame.
        let pixelBuffer = frame.capturedImage
        let transform = frame.camera.transform
        let trackingState = frame.camera.trackingState
        let mapping = frame.worldMappingStatus
        let timestamp = frame.timestamp
        let marker = frame.anchors.first { $0.name == Self.markerAnchorName }?.transform
        MainActor.assumeIsolated {
            self.handle(transform: transform, tracking: trackingState, mapping: mapping, marker: marker)
            self.maybeRunOCR(pixelBuffer, timestamp: timestamp)
        }
    }

    nonisolated func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
        let names = anchors.compactMap(\.name)
        MainActor.assumeIsolated {
            if names.contains(Self.markerAnchorName) { self.markerSeen = true }
        }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        let msg = error.localizedDescription
        MainActor.assumeIsolated { self.status = "Session failed: \(msg)" }
    }

    nonisolated func sessionWasInterrupted(_ session: ARSession) {
        MainActor.assumeIsolated {
            self.status = "Interrupted — arrows hidden; rescan required"
            self.removeArrows()
        }
    }

    nonisolated func sessionInterruptionEnded(_ session: ARSession) {
        MainActor.assumeIsolated { self.status = "Interruption ended — calibration is stale; restart or rescan" }
    }

    private func handle(transform: simd_float4x4, tracking: ARCamera.TrackingState, mapping: ARFrame.WorldMappingStatus,
                        marker: simd_float4x4?) {
        trackingText = describe(tracking)
        mappingText = describe(mapping)
        let p = ARProjection.horizontal(worldX: Double(transform.columns.3.x), worldZ: Double(transform.columns.3.z))
        let f = -transform.columns.2
        let heading = ARProjection.horizontalHeading(forwardX: Double(f.x), forwardY: Double(f.y), forwardZ: Double(f.z))
        poseText = String(format: "AR (%.2f, %.2f) h=%.2f m · heading %@", p.x, p.y, Double(transform.columns.3.y),
                          heading.map { String(format: "%.0f°", $0 * 180 / .pi) } ?? "n/a (too steep)")

        if case .normal = tracking {} else if !arrows.isEmpty {
            // Hide spatial arrows whenever tracking is not normal.
            arrowAnchor?.isEnabled = false
        }
        if case .normal = tracking { arrowAnchor?.isEnabled = true }

        if let t0 = relocalizeStart {
            // Success requires BOTH normal tracking and the saved marker anchor present in the
            // current frame; normal tracking alone is not proof of correct relocalization.
            let elapsed = Date().timeIntervalSince(t0)
            let isNormal: Bool = { if case .normal = tracking { return true }; return false }()
            if isNormal && trackingNormalAt == nil { trackingNormalAt = elapsed }
            if isNormal, let m = marker {
                let d = simd_distance(SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z),
                                      SIMD3(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z))
                status = String(format: "Relocalized in %.1f s · marker restored ✓ (%.1f m from you)", elapsed, d)
                relocalizeStart = nil
            } else if elapsed > Self.relocalizeTimeout {
                status = trackingNormalAt.map {
                    String(format: "FAILED: tracking normal at %.1f s but marker never restored (map not matched). Reset; fallback: OCR", $0)
                } ?? "FAILED: no relocalization within \(Int(Self.relocalizeTimeout)) s. Reset; fallback: OCR"
                start(initialWorldMap: nil)
            } else {
                status = String(format: "Relocalizing… %.0f s (tracking: %@, marker: %@)", elapsed,
                                trackingText, markerSeen ? "added" : "not yet")
            }
        }
        lastTrackingState = tracking
    }

    private func isRelocalizing(_ s: ARCamera.TrackingState) -> Bool {
        if case .limited(.relocalizing) = s { return true }
        return false
    }

    // MARK: OCR (≈3 fps, one request in flight, central ROI, portrait orientation)

    private func maybeRunOCR(_ buffer: CVPixelBuffer, timestamp: TimeInterval) {
        guard !ocrInFlight, Date().timeIntervalSince(lastOCR) >= ocrInterval else { return }
        ocrInFlight = true; lastOCR = Date()
        let sid = sessionId
        ocrQueue.async {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            request.regionOfInterest = CGRect(x: 0.2, y: 0.25, width: 0.6, height: 0.5)
            // Back camera buffer is landscape; .right yields upright text for a portrait phone.
            let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .right)
            try? handler.perform([request])
            let strings = (request.results ?? []).compactMap { $0.topCandidates(1).first }
                .filter { $0.confidence >= 0.5 }.map(\.string)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.ocrFinished(strings, sessionId: sid) }
            }
        }
    }

    private func ocrFinished(_ strings: [String], sessionId sid: UUID) {
        ocrInFlight = false
        guard sid == sessionId else { return } // stale result from a reset session
        ocrText = strings.joined(separator: " | ")
        let ids = strings.flatMap { SignText.candidates(observed: $0, checkpoints: checkpoints).map(\.id) }
        switch tracker.add(candidateIds: Array(Set(ids)), at: Date()) {
        case .pending: signDecision = ids.isEmpty ? "—" : "Seen: \(Set(ids).sorted().joined(separator: ", ")) (confirming…)"
        case .confirmed(let id): signDecision = "Confirmed checkpoint \(id)"
        case .ambiguous(let ids): signDecision = "Ambiguous: \(ids.joined(separator: ", ")) — choose manually"
        }
    }

    // MARK: Arrows (reused entities, 2.5 m apart, along current horizontal heading)

    func placeArrows() {
        guard let view = arView, let frame = view.session.currentFrame else { return }
        guard case .normal = frame.camera.trackingState else { status = "Wait for normal tracking"; return }
        let t = frame.camera.transform
        let f = -t.columns.2
        guard let heading = ARProjection.horizontalHeading(forwardX: Double(f.x), forwardY: Double(f.y), forwardZ: Double(f.z)) else {
            status = "Hold the phone more upright"; return
        }
        let camY = t.columns.3.y
        // Floor height: highest detected horizontal plane below the camera, else floating fallback.
        let floorY = frame.anchors.compactMap { $0 as? ARPlaneAnchor }
            .filter { $0.alignment == .horizontal && $0.transform.columns.3.y < camY - 0.5 }
            .map { $0.transform.columns.3.y }.max()
        arrowsFloating = floorY == nil
        let y = (floorY ?? (camY - 1.2)) + 0.05

        if arrowAnchor == nil {
            let anchor = AnchorEntity(world: .zero)
            arrows = (0..<4).map { _ in Self.makeArrow() }
            arrows.forEach { anchor.addChild($0) }
            view.scene.addAnchor(anchor)
            arrowAnchor = anchor
        }
        arrowAnchor?.isEnabled = true
        let origin = ARProjection.horizontal(worldX: Double(t.columns.3.x), worldZ: Double(t.columns.3.z))
        let dir = Vec2.unit(heading: heading)
        // Yaw so the arrow's local -Z points along `dir` (world: x = dir.x, z = -dir.y).
        let yaw = Float(heading - .pi / 2)
        for (i, arrow) in arrows.enumerated() {
            let p = origin + dir * (2.0 + 2.5 * Double(i))
            let w = ARProjection.world(fromHorizontal: p)
            arrow.position = SIMD3(Float(w.x), y, Float(w.z))
            arrow.orientation = simd_quatf(angle: yaw, axis: [0, 1, 0])
        }
        status = arrowsFloating ? "Arrows placed (floating: no floor plane yet)" : "Arrows placed on detected floor"
    }

    private func removeArrows() {
        arrowAnchor?.removeFromParent(); arrowAnchor = nil; arrows = []
    }

    /// Chevron pointing along local -Z, built from two thin boxes (no LiDAR or bundled assets).
    private static func makeArrow() -> ModelEntity {
        let mat = SimpleMaterial(color: UIColor(red: 0.89, green: 0.10, blue: 0.22, alpha: 0.9), isMetallic: false)
        let bar = MeshResource.generateBox(size: [0.06, 0.02, 0.45], cornerRadius: 0.01)
        let root = ModelEntity()
        for sign: Float in [-1, 1] {
            let arm = ModelEntity(mesh: bar, materials: [mat])
            arm.orientation = simd_quatf(angle: sign * .pi / 4, axis: [0, 1, 0])
            arm.position = [sign * 0.14, 0, 0.14]
            root.addChild(arm)
        }
        return root
    }

    // MARK: World map save / load

    func saveWorldMap() {
        guard let session = arView?.session, let frame = session.currentFrame else { return }
        switch frame.worldMappingStatus {
        case .mapped, .extending: break
        default: status = "Map not ready (\(describe(frame.worldMappingStatus))): walk slowly and look around"; return
        }
        // Marker anchor at current camera pose lets a later load verify it restored the right place.
        session.add(anchor: ARAnchor(name: Self.markerAnchorName, transform: frame.camera.transform))
        let url = documentsMapURL
        status = "Saving…"
        // Give ARKit a moment to register the new anchor before snapshotting the map.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
          session.getCurrentWorldMap { [weak self] map, error in
            let result: Result<(Int, Bool), Error> = Result {
                guard let map else { throw error ?? CocoaError(.fileWriteUnknown) }
                let hasMarker = map.anchors.contains { $0.name == ProbeSession.markerAnchorName }
                let data = try NSKeyedArchiver.archivedData(withRootObject: map, requiringSecureCoding: true)
                try data.write(to: url, options: [.atomic, .completeFileProtection])
                return (data.count, hasMarker)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    switch result {
                    case .success(let (bytes, hasMarker)):
                        self?.savedMapURL = url
                        self?.status = String(format: "Saved world map (%.1f MB) · marker in map %@", Double(bytes) / 1e6,
                                              hasMarker ? "✓" : "✗ (save again)")
                    case .failure(let e): self?.status = "Save failed: \(e.localizedDescription)"
                    }
                }
            }
          }
        }
    }

    func loadWorldMap(from url: URL) {
        do {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            guard let map = try NSKeyedUnarchiver.unarchivedObject(ofClass: ARWorldMap.self, from: data) else {
                status = "File is not an ARWorldMap"; return
            }
            start(initialWorldMap: map)
        } catch {
            status = "Load failed: \(error.localizedDescription)"
        }
    }

    // MARK: Descriptions

    private func describe(_ s: ARCamera.TrackingState) -> String {
        switch s {
        case .normal: return "normal"
        case .notAvailable: return "not available"
        case .limited(let r):
            switch r {
            case .initializing: return "limited: initializing"
            case .excessiveMotion: return "limited: excessive motion"
            case .insufficientFeatures: return "limited: insufficient features"
            case .relocalizing: return "limited: relocalizing"
            @unknown default: return "limited"
            }
        }
    }

    private func describe(_ m: ARFrame.WorldMappingStatus) -> String {
        switch m {
        case .notAvailable: return "not available"
        case .limited: return "limited"
        case .extending: return "extending"
        case .mapped: return "mapped"
        @unknown default: return "unknown"
        }
    }
}

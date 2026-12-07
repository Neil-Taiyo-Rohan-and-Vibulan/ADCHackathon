import SwiftUI
import ARKit
import RealityKit
import TerpFinderCore

struct NavigationARView: View {
    let dataset: BuildingDataset
    let destination: Room

    @Environment(\.dismiss) private var dismiss
    @StateObject private var session: NavigationSession
    @State private var showManualPicker = false

    init(dataset: BuildingDataset, destination: Room) {
        self.dataset = dataset
        self.destination = destination
        _session = StateObject(wrappedValue: NavigationSession(dataset: dataset, destination: destination))
    }

    var body: some View {
        ZStack {
            if session.cameraDenied {
                cameraDeniedView
            } else {
                NavigationARContainer(session: session).ignoresSafeArea()
                if session.phase == .navigating {
                    navigatingOverlay
                } else {
                    overlay
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .onDisappear { session.stop() }
        .sheet(isPresented: $showManualPicker) { manualPicker }
    }

    // MARK: Overlay

    private var overlay: some View {
        VStack(spacing: 12) {
            hud
            Spacer()
            if session.phase == .scanning || session.confirmingCheckpoint != nil {
                GuideBox().frame(maxWidth: 280, maxHeight: 180)
                Spacer()
            }
            controls
        }
        .padding()
    }

    private var hud: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(session.destinationTitle).font(.headline)
            switch session.phase {
            case .scanning:
                Text("Point the camera at a nearby room sign").font(.subheadline)
                if !session.lastOCRText.isEmpty {
                    Text("Camera reads: \(session.lastOCRText)").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if let t = session.unknownRoomToken {
                    Text("Room \(t) isn't on the map yet — try another nearby sign").font(.footnote.bold()).foregroundStyle(.orange)
                }
            case .confirming:
                if session.findingWall {
                    Text("Finding the wall…").font(.subheadline)
                } else if let cp = session.confirmingCheckpoint {
                    Text("Sign \(cp.signText) found. Keep the sign inside the box and tap Lock position. You don't need to stand straight on.")
                        .font(.subheadline)
                }
            case .navigating:
                if session.trackingLimited {
                    Text("Tracking limited — move slowly").font(.title3.bold()).foregroundStyle(.orange)
                } else {
                    Text(session.maneuverText).font(.title2.bold())
                    Text(session.remainingText).font(.subheadline)
                }
                badge
                walkBanner
                if session.offRoute && !session.trackingLimited {
                    Text("You may be off route — rescan a sign").font(.subheadline.bold()).foregroundStyle(.red)
                }
            case .arrived:
                Text("You've arrived at \(destination.roomNumber)").font(.title2.bold())
            case .needsRescan:
                Text("Position lost — scan a sign again").font(.title3.bold()).foregroundStyle(.orange)
            }
            if let m = session.message { Text(m).font(.footnote).foregroundStyle(.red) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder private var walkBanner: some View {
        if session.calibrationMethod == .walkPending {
            Text("Walk a few steps down the hallway to line up the arrow").font(.subheadline.bold()).foregroundStyle(.orange)
        }
    }

    private var navigatingOverlay: some View {
        VStack(spacing: 10) {
            findMyPanel
            if let rc = session.checkpointPrompt, !session.trackingLimited {
                Label("Glance at room \(rc.checkpoint.signText)'s sign on your \(rc.onLeft ? "left" : "right")",
                      systemImage: rc.onLeft ? "arrow.turn.up.left" : "arrow.turn.up.right")
                    .font(.subheadline.bold())
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
            }
            if let toast = session.toast {
                Text(toast).font(.subheadline.bold()).padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .accessibilityElement(children: .combine)
            }
            Spacer()
            navButtons
        }
        .padding()
    }

    private var findMyPanel: some View {
        VStack(spacing: 6) {
            Text(session.destinationTitle).font(.headline).multilineTextAlignment(.center)
            Image(systemName: "arrow.up")
                .font(.system(size: 90, weight: .bold))
                .foregroundStyle(session.trackingLimited ? Color.gray : (session.isFacingTarget ? Color.green : Color.terpRed))
                .rotationEffect(.radians(-session.displayedBearing))
                .accessibilityHidden(true)
            if session.trackingLimited {
                Text("Tracking limited — move slowly").font(.title3.bold()).foregroundStyle(.orange)
            } else {
                Text("\(session.remainingMeters) m").font(.system(size: 40, weight: .bold, design: .rounded))
                Text(session.maneuverText).font(.title3.bold()).multilineTextAlignment(.center)
            }
            badge
            walkBanner.multilineTextAlignment(.center)
            if session.offRoute && !session.trackingLimited {
                Text("You may be off route — rescan a sign").font(.subheadline.bold()).foregroundStyle(.red)
            }
            Text("Hold your phone in front of you").font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var navButtons: some View {
        HStack {
            Button("Rescan") { session.rescan() }
                .buttonStyle(.borderedProminent)
                .accessibilityLabel("Rescan a sign")
            Button("End") { dismiss() }
                .buttonStyle(.bordered)
                .accessibilityLabel("End navigation")
        }
    }

    private var badge: some View {
        HStack(spacing: 6) {
            Circle().fill(session.trackingLimited ? Color.orange : Color.green).frame(width: 10, height: 10)
            Text(session.trackingLimited ? "Tracking limited" : "Calibrated").font(.footnote)
            if session.floatingArrows && !session.trackingLimited {
                Text("· Floating arrows (floor not detected)").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var controls: some View {
        VStack(spacing: 10) {
            switch session.phase {
            case .scanning:
                ForEach(session.ambiguousCheckpoints) { cp in
                    Button("Use sign \(cp.signText)") { session.chooseCheckpoint(cp) }
                        .buttonStyle(.borderedProminent)
                        .accessibilityLabel("Use sign \(cp.signText)")
                }
                Button("Choose sign manually") { showManualPicker = true }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Choose sign manually")
            case .confirming:
                if !session.findingWall {
                    Button("Lock position") { session.confirmFacing() }
                        .buttonStyle(.borderedProminent)
                        .accessibilityLabel("Lock position")
                }
                Button("Back to scanning") { session.cancelConfirming() }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Back to scanning")
            case .arrived:
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel("Done")
            case .navigating, .needsRescan:
                EmptyView()
            }
            if session.phase == .navigating || session.phase == .needsRescan {
                navButtons
            } else if session.phase != .arrived {
                Button("End") { dismiss() }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("End navigation")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private var manualPicker: some View {
        NavigationStack {
            List(session.checkpoints) { cp in
                Button(cp.signText) {
                    showManualPicker = false
                    session.chooseCheckpoint(cp)
                }
                .accessibilityLabel("Sign \(cp.signText)")
            }
            .navigationTitle("Choose sign")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showManualPicker = false } }
            }
            .overlay { if session.checkpoints.isEmpty { Text("No signs available on this floor") } }
        }
    }

    private var cameraDeniedView: some View {
        VStack(spacing: 16) {
            Image(systemName: "camera.fill").font(.largeTitle)
            Text("Camera access is off").font(.headline)
            Text("TerpFinder needs the camera to read room signs and draw arrows. Frames stay on this device and are never stored.")
                .font(.subheadline).multilineTextAlignment(.center)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            .buttonStyle(.borderedProminent)
            .accessibilityLabel("Open Settings to allow camera access")
            Button("Close") { dismiss() }.accessibilityLabel("Close")
        }
        .foregroundStyle(.white)
        .padding()
    }
}

private struct GuideBox: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 12)
            .stroke(style: StrokeStyle(lineWidth: 3, dash: [10, 8]))
            .foregroundStyle(.white)
            .accessibilityHidden(true)
    }
}

private struct NavigationARContainer: UIViewRepresentable {
    let session: NavigationSession

    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        session.attach(view)
        return view
    }

    func updateUIView(_ uiView: ARView, context: Context) {}

    static func dismantleUIView(_ uiView: ARView, coordinator: ()) { uiView.session.pause() }
}

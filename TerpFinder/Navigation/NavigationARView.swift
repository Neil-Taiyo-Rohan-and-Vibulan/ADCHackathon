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
                overlay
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
            if session.phase == .scanning {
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
            case .confirming:
                if let cp = session.confirmingCheckpoint {
                    Text("Stand about 1.5 m in front of sign \(cp.signText), facing it, then tap I'm facing the sign")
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
                Button("I'm facing the sign") { session.confirmFacing() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel("I'm facing the sign")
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
                HStack {
                    Button("Rescan") { session.rescan() }
                        .buttonStyle(.borderedProminent)
                        .accessibilityLabel("Rescan a sign")
                    Button("End") { dismiss() }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("End navigation")
                }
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

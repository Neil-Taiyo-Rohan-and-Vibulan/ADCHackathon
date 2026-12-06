import SwiftUI
import RealityKit
import UniformTypeIdentifiers
import TerpFinderCore

struct ProbeView: View {
    let checkpoints: [Checkpoint]
    @StateObject private var probe = ProbeSession()
    @State private var importing = false

    var body: some View {
        ZStack(alignment: .bottom) {
            ARViewContainer(probe: probe)
                .ignoresSafeArea()
            // Centre guide matching the OCR region of interest.
            RoundedRectangle(cornerRadius: 12)
                .stroke(.white.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [8]))
                .frame(width: 240, height: 200)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
            panel
        }
        .navigationTitle("Probe")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { probe.checkpoints = checkpoints }
        .onDisappear { probe.stop() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            if case .success(let url) = result { probe.loadWorldMap(from: url) }
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                Text("Tracking: \(probe.trackingText) · Mapping: \(probe.mappingText)")
                Text(probe.poseText)
                Text("OCR: \(probe.ocrText.isEmpty ? "—" : probe.ocrText)").lineLimit(2)
                Text("Sign: \(probe.signDecision)")
                if !probe.status.isEmpty { Text(probe.status).bold() }
            }
            .font(.caption.monospaced())
            HStack {
                Button("Arrows") { probe.placeArrows() }
                Button("Save map") { probe.saveWorldMap() }
                Menu("Load map") {
                    if let url = probe.savedMapURL {
                        Button("This phone's saved map") { probe.loadWorldMap(from: url) }
                    }
                    Button("Import file (other phone)…") { importing = true }
                }
                if let url = probe.savedMapURL {
                    ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("Share saved world map")
                }
                Button("Reset") { probe.start(initialWorldMap: nil) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding()
    }
}

private struct ARViewContainer: UIViewRepresentable {
    let probe: ProbeSession

    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        probe.attach(view)
        return view
    }

    func updateUIView(_ uiView: ARView, context: Context) {}
}

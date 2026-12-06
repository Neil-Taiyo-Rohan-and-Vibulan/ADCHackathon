import SwiftUI
import TerpFinderCore

/// Phase 0 home: loads the bundled synthetic dataset, previews a route, and links to device probes.
struct HomeView: View {
    @State private var dataset: BuildingDataset?
    @State private var loadError: String?
    @State private var issues: [ValidationIssue] = []
    @State private var startRoomId: EntityID?
    @State private var destinationRoomId: EntityID?

    var body: some View {
        NavigationStack {
            List {
                if let ds = dataset {
                    Section {
                        LabeledContent("Building", value: ds.building.name)
                        LabeledContent("Release", value: "v\(ds.release.version)")
                        if ds.isSynthetic {
                            Label("Synthetic development data — not a real building", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                        if !issues.isEmpty {
                            Label("\(issues.count) validation issue(s)", systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                        }
                    }
                    Section("Route preview (manual start)") {
                        roomPicker("Start", selection: $startRoomId, rooms: ds.rooms)
                        roomPicker("Destination", selection: $destinationRoomId, rooms: ds.rooms)
                        routeSummary(ds)
                    }
                } else if let loadError {
                    Label(loadError, systemImage: "xmark.octagon").foregroundStyle(.red)
                } else {
                    ProgressView()
                }
                Section("Phase 0 device probes") {
                    NavigationLink {
                        ProbeView(checkpoints: dataset?.checkpoints ?? [])
                    } label: {
                        Label("AR + OCR + world map probe", systemImage: "arkit")
                    }
                    Text("Probes need a physical iPhone. The simulator has no camera or AR tracking.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    Text("TerpFinder is not for emergency navigation and does not detect obstacles. Look around while walking.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("TerpFinder")
        }
        .task { load() }
    }

    private func roomPicker(_ title: String, selection: Binding<EntityID?>, rooms: [Room]) -> some View {
        Picker(title, selection: selection) {
            Text("Choose…").tag(EntityID?.none)
            ForEach(rooms.filter(\.isPublic)) { r in
                Text("\(r.roomNumber) · \(r.displayName)").tag(EntityID?.some(r.id))
            }
        }
    }

    @ViewBuilder
    private func routeSummary(_ ds: BuildingDataset) -> some View {
        if let s = ds.rooms.first(where: { $0.id == startRoomId }),
           let d = ds.rooms.first(where: { $0.id == destinationRoomId }) {
            let graph = NavigationGraph(dataset: ds, floorId: d.floorId)
            switch Result(catching: { try graph.shortestRoute(from: .node(s.doorwayNodeId), to: d.doorwayNodeId) }) {
            case .success(let route):
                LabeledContent("Distance", value: String(format: "%.1f m", route.distanceMeters))
                ForEach(Array(route.maneuvers.enumerated()), id: \.offset) { _, m in
                    LabeledContent(m.kind.rawValue, value: String(format: "at %.1f m", m.distanceFromStartMeters))
                }
            case .failure(let error):
                Label("No route: \(String(describing: error))", systemImage: "exclamationmark.triangle")
            }
        }
    }

    private func load() {
        guard dataset == nil else { return }
        do {
            let ds = try DatasetCodec.syntheticFixture()
            issues = DatasetValidator.validate(ds)
            dataset = ds
        } catch {
            loadError = "Could not load bundled dataset: \(error.localizedDescription)"
        }
    }
}

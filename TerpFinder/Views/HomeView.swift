import SwiftUI
import TerpFinderCore

/// Home: pick a building, where you are and where you are going, then start navigation.
struct HomeView: View {
    @State private var datasets: [BuildingDataset] = BuildingCatalog.bundled()
    @State private var buildingId: EntityID?
    @State private var startId: EntityID?
    @State private var roomId: EntityID?
    @State private var navigating = false

    private var selectedDataset: BuildingDataset? { datasets.first { $0.building.id == buildingId } }
    private var selectedRoom: Room? { selectedDataset?.publicRooms.first { $0.id == roomId } }
    private var startRoom: Room? { selectedDataset?.publicRooms.first { $0.id == startId } }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                ScrollView {
                    VStack(spacing: 16) {
                        SearchableSelectionCard(
                            title: "Building", systemImage: "building.2", placeholder: "Select a building",
                            items: datasets.map(\.building), selection: $buildingId,
                            label: { $0.name }, searchText: { $0.name },
                            footer: { warning }
                        )
                        SearchableSelectionCard(
                            title: "Starting room", systemImage: "figure.stand", placeholder: "Room you're next to",
                            disabledHint: "Choose a building first",
                            items: selectedDataset?.publicRooms ?? [], selection: $startId,
                            label: { "\($0.roomNumber) · \($0.displayName)" },
                            searchText: { "\($0.roomNumber) \($0.displayName)" },
                            isEnabled: selectedDataset != nil
                        )
                        SearchableSelectionCard(
                            title: "Destination", systemImage: "mappin.and.ellipse", placeholder: "Select a room",
                            disabledHint: "Choose a building first",
                            items: selectedDataset?.publicRooms ?? [], selection: $roomId,
                            label: { "\($0.roomNumber) · \($0.displayName)" },
                            searchText: { "\($0.roomNumber) \($0.displayName)" },
                            isEnabled: selectedDataset != nil
                        )
                    }
                    .padding(.top, 8)
                    .padding(.horizontal, 4)
                }
                Button {
                    navigating = true
                } label: {
                    Text("Start Navigation").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(Color.terpRed)
                .disabled(selectedRoom == nil || startRoom == nil || startRoom?.floorId != selectedRoom?.floorId)
                Text("Not for emergency navigation. Watch where you walk.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding()
            .background(Color(.systemBackground))
            .navigationTitle("TerpFinder")
            .onChange(of: buildingId) { _, _ in roomId = nil; startId = nil }
            .fullScreenCover(isPresented: $navigating) {
                if let ds = selectedDataset, let start = startRoom, let room = selectedRoom {
                    NavigationView(dataset: ds, start: start, destination: room)
                }
            }
        }
    }

    @ViewBuilder private var warning: some View {
        if let ds = selectedDataset {
            if let notice = ds.notice {
                Text(notice).font(.caption).foregroundStyle(.orange)
            } else if ds.isSynthetic {
                Text("Synthetic development data, not a real building.").font(.caption).foregroundStyle(.orange)
            }
        }
    }
}

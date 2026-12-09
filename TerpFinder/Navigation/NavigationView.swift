import SwiftUI
import TerpFinderCore

/// Find My-style arrow. Phone held flat, top of the phone pointing where you walk.
struct NavigationView: View {
    @StateObject private var session: NavigationSession
    @Environment(\.dismiss) private var dismiss
    @State private var showRelocate = false
    @State private var relocateId: EntityID?

    init(dataset: BuildingDataset, start: Room, destination: Room) {
        _session = StateObject(wrappedValue: NavigationSession(dataset: dataset, start: start, destination: destination))
    }

    var body: some View {
        VStack(spacing: 16) {
            Text(session.destinationTitle).font(.headline).multilineTextAlignment(.center)
            if let toast = session.toast {
                Text(toast).font(.subheadline.bold()).padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Color(.secondarySystemBackground), in: Capsule())
            }
            Spacer()
            if let msg = session.unavailableMessage {
                Text(msg).font(.title3.bold()).foregroundStyle(.orange).multilineTextAlignment(.center)
            } else if session.arrived {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 160)).foregroundStyle(.green)
                Text("You've arrived at \(session.destination.roomNumber)").font(.title2.bold())
            } else {
                Image(systemName: "arrow.up")
                    .font(.system(size: 200, weight: .bold))
                    .foregroundStyle(session.isFacingTarget ? Color.green : Color.terpRed)
                    .rotationEffect(.radians(-session.displayedBearing))
                    .accessibilityHidden(true)
                Text("\(session.remainingMeters) m").font(.system(size: 64, weight: .bold, design: .rounded))
                Text(session.maneuverText).font(.title2.bold()).multilineTextAlignment(.center)
                if session.compassNeedsCalibration {
                    Text("Compass calibrating — move the phone in a figure 8").font(.subheadline.bold()).foregroundStyle(.orange)
                }
                Text("Hold your phone flat, top pointing where you walk").font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            if !session.arrived, let room = session.alignRoom {
                Button("Arrow off? Point at room \(room.roomNumber) and tap to align") { session.align() }
                    .font(.footnote)
                    .buttonStyle(.bordered)
            }
            Text(session.debugText).font(.caption2.monospaced()).foregroundStyle(.secondary)
            HStack {
                Button("I'm at…") { relocateId = nil; showRelocate = true }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Set my current room")
                Button(session.arrived ? "Done" : "End") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground).ignoresSafeArea())
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true; session.start() }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false; session.stop() }
        .sheet(isPresented: $showRelocate) {
            RoomPickerSheet(title: "I'm at room…", rooms: session.dataset.publicRooms.filter { $0.floorId == session.destination.floorId }) { room in
                showRelocate = false
                session.relocate(to: room)
            }
        }
    }
}

/// Searchable room list in a sheet.
struct RoomPickerSheet: View {
    let title: String
    let rooms: [Room]
    let onPick: (Room) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    private var filtered: [Room] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? rooms : rooms.filter { "\($0.roomNumber) \($0.displayName)".localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationStack {
            List(filtered) { room in
                Button("\(room.roomNumber) · \(room.displayName)") { onPick(room) }
                    .foregroundStyle(.primary)
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search rooms")
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

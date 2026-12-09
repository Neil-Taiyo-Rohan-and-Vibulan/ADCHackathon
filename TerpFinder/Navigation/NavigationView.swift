import SwiftUI
import TerpFinderCore

/// Scan the door sign of the room you're next to, then follow the Find My-style arrow
/// (phone held flat, top of the phone pointing where you walk).
struct NavigationView: View {
    @StateObject private var session: NavigationSession
    @Environment(\.dismiss) private var dismiss
    @State private var showRoomPicker = false

    init(dataset: BuildingDataset, destination: Room) {
        _session = StateObject(wrappedValue: NavigationSession(dataset: dataset, destination: destination))
    }

    var body: some View {
        Group {
            if let msg = session.unavailableMessage {
                VStack(spacing: 16) {
                    Text(msg).font(.title3.bold()).foregroundStyle(.orange).multilineTextAlignment(.center)
                    Button("Close") { dismiss() }.buttonStyle(.borderedProminent)
                }.padding()
            } else if session.phase == .scanning {
                scanScreen
            } else {
                arrowScreen
            }
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true; session.start() }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false; session.stop() }
        .sheet(isPresented: $showRoomPicker) {
            RoomPickerSheet(title: "I'm at room…", rooms: session.floorRooms) { room in
                showRoomPicker = false
                session.setStart(room)
            }
        }
    }

    // MARK: Scan

    private var scanScreen: some View {
        ZStack {
            if SignScanner.isDenied {
                Color.black.ignoresSafeArea()
                VStack(spacing: 12) {
                    Text("Camera access is off").font(.headline)
                    Text("Allow it in Settings to scan the door sign, or pick your room below.")
                        .font(.subheadline).multilineTextAlignment(.center)
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
                .foregroundStyle(.white).padding()
            } else {
                CameraPreview(session: session.scanner.session).ignoresSafeArea()
                RoundedRectangle(cornerRadius: 12)
                    .stroke(style: StrokeStyle(lineWidth: 3, dash: [10, 8]))
                    .foregroundStyle(.white)
                    .frame(width: 260, height: 160)
                    .accessibilityHidden(true)
            }
            VStack(spacing: 10) {
                VStack(spacing: 4) {
                    Text("To: \(session.destinationTitle)").font(.subheadline.bold())
                    Text("Face the door of the room you're next to and point the camera at its number sign")
                        .font(.subheadline).multilineTextAlignment(.center)
                    if !session.lastReadText.isEmpty {
                        Text("Camera reads: \(session.lastReadText)").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                Spacer()
                HStack {
                    Button("Pick room manually") { showRoomPicker = true }
                        .buttonStyle(.borderedProminent)
                    Button(session.startRoom == nil ? "Cancel" : "Back") {
                        if session.startRoom == nil { dismiss() } else { session.cancelRescan() }
                    }
                    .buttonStyle(.bordered)
                }
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
            .padding()
        }
        .background(Color.black.ignoresSafeArea())
    }

    // MARK: Navigate

    private var arrowScreen: some View {
        VStack(spacing: 16) {
            Text(session.destinationTitle).font(.headline).multilineTextAlignment(.center)
            if let toast = session.toast {
                Text(toast).font(.subheadline.bold()).padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Color(.secondarySystemBackground), in: Capsule())
            }
            Spacer()
            if session.phase == .arrived {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 160)).foregroundStyle(.green)
                Text("You've arrived at \(session.destination.roomNumber)").font(.title2.bold())
                Button("Not here yet? Set my room") { showRoomPicker = true }
                    .buttonStyle(.bordered)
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
            if session.phase == .navigating, let room = session.alignRoom {
                Button("Arrow off? Point at room \(room.roomNumber) and tap to align") { session.align() }
                    .font(.footnote)
                    .buttonStyle(.bordered)
            }
            Text(session.debugText).font(.caption2.monospaced()).foregroundStyle(.secondary)
            HStack {
                if session.phase == .navigating {
                    Button("Rescan sign") { session.rescan() }
                        .buttonStyle(.bordered)
                    Button("I'm at…") { showRoomPicker = true }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Set my current room")
                }
                Button(session.phase == .arrived ? "Done" : "End") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground).ignoresSafeArea())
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

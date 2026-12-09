import SwiftUI
import TerpFinderCore

/// Scan the door sign of the room you're next to, then follow the route on the floor map
/// (phone held flat, top of the phone pointing where you walk).
struct NavigationView: View {
    @StateObject private var session: NavigationSession
    @Environment(\.dismiss) private var dismiss
    @State private var showRoomPicker = false
    @State private var follow = true
    @State private var headingUp = true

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
        ZStack {
            FloorMapView(session: session, follow: $follow, headingUp: $headingUp)
                .ignoresSafeArea()
            VStack(spacing: 8) {
                banner
                Spacer()
                if session.phase == .navigating { mapControls }
                bottomBar
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            if session.phase == .arrived { arrivedCard }
        }
    }

    /// Google Maps-style instruction card: turn icon, distance to the turn, instruction, total remaining.
    private var banner: some View {
        VStack(spacing: 4) {
            HStack(spacing: 14) {
                Image(systemName: session.phase == .arrived ? "checkmark.circle.fill" : Self.icon(session.maneuverKind))
                    .font(.system(size: 34, weight: .bold))
                    .frame(width: 48, height: 48)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    if session.phase == .navigating, let d = session.maneuverDistance {
                        Text("\(d) m").font(.title.bold().monospacedDigit())
                    }
                    Text(session.phase == .arrived ? "Arrived at \(session.destination.roomNumber)" : session.maneuverText)
                        .font(.headline)
                }
                Spacer()
            }
            .foregroundStyle(.white)
            HStack {
                Text(session.destinationTitle).lineLimit(1)
                Spacer()
                if session.phase == .navigating { Text("\(session.remainingMeters) m left").monospacedDigit() }
            }
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.85))
            if let toast = session.toast { Text(toast).font(.caption.bold()).foregroundStyle(.white) }
        }
        .padding(14)
        .background(Color(red: 0.06, green: 0.45, blue: 0.29), in: RoundedRectangle(cornerRadius: 16))
    }

    private static func icon(_ k: ManeuverKind) -> String {
        switch k {
        case .left: return "arrow.turn.up.left"
        case .slightLeft: return "arrow.up.left"
        case .right: return "arrow.turn.up.right"
        case .slightRight: return "arrow.up.right"
        case .uTurn: return "arrow.uturn.down"
        case .arrive: return "mappin.circle.fill"
        case .depart: return "figure.walk"
        case .straight: return "arrow.up"
        }
    }

    private var mapControls: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text(session.debugText).font(.system(size: 9).monospaced()).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(spacing: 8) {
                if !follow {
                    Button { follow = true } label: { Image(systemName: "location.fill").frame(width: 40, height: 40) }
                        .background(.regularMaterial, in: Circle())
                        .accessibilityLabel("Recenter")
                }
                Button { headingUp.toggle() } label: {
                    Image(systemName: headingUp ? "location.north.line.fill" : "location.north.fill").frame(width: 40, height: 40)
                }
                .background(.regularMaterial, in: Circle())
                .accessibilityLabel(headingUp ? "Switch to north up" : "Switch to route up")
            }
        }
    }

    private var bottomBar: some View {
        HStack {
            if session.phase == .navigating {
                Button("Rescan sign") { session.rescan() }.buttonStyle(.bordered)
                Button("I'm at…") { showRoomPicker = true }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Set my current room")
            }
            Button(session.phase == .arrived ? "Done" : "End") { dismiss() }.buttonStyle(.borderedProminent)
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private var arrivedCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 64)).foregroundStyle(.green)
            Text("You've arrived at \(session.destination.roomNumber)").font(.title2.bold()).multilineTextAlignment(.center)
            Button("Done") { dismiss() }.buttonStyle(.borderedProminent)
            Button("Not here yet? Set my room") { showRoomPicker = true }.buttonStyle(.bordered)
        }
        .padding(20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .padding(30)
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
            List {
                // Plain search field (not .searchable): with .searchable active, dismissing the sheet only ended the search.
                TextField("Search rooms", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                    .listRowSeparator(.hidden)
                ForEach(filtered) { room in
                    Button("\(room.roomNumber) · \(room.displayName)") { onPick(room) }
                        .foregroundStyle(.primary)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

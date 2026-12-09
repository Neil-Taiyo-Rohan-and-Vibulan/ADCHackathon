import SwiftUI
import TerpFinderCore

/// Scan the door sign of the room you're next to, then follow the route on the floor map
/// (phone held flat, top of the phone pointing where you walk).
struct NavigationView: View {
    @StateObject private var session: NavigationSession
    @Environment(\.dismiss) private var dismiss
    @State private var showRoomPicker = false
    @State private var pickedRoom: Room?
    @State private var follow = true
    @State private var headingUp = true

    init(dataset: BuildingDataset, destination: Room) {
        _session = StateObject(wrappedValue: NavigationSession(dataset: dataset, destination: destination))
    }

    var body: some View {
        // ZStack (not Group): modifiers on a Group apply to each child, so onAppear/onDisappear would fire again
        // whenever the scan screen swaps to the map, stopping ARKit and the motion updates mid-trip.
        ZStack {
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
        .preferredColorScheme(.dark)
        .tint(Color.umdRed)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true; session.start() }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false; session.stop() }
        // Apply the picked room only after the sheet has fully closed: switching screens while the sheet
        // is still up left it stuck open.
        .sheet(isPresented: $showRoomPicker, onDismiss: {
            if let room = pickedRoom { pickedRoom = nil; session.setStart(room) }
        }) {
            RoomPickerSheet(title: "I'm at room…", rooms: session.floorRooms) { room in
                pickedRoom = room
                showRoomPicker = false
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
                    .foregroundStyle(Color.umdGold)
                    .frame(width: 260, height: 160)
                    .accessibilityHidden(true)
            }
            VStack(spacing: 10) {
                VStack(spacing: 4) {
                    Text("To: \(session.destinationTitle)").font(.subheadline.bold())
                    Text("Face the door of the room you're next to and point the camera at its number sign")
                        .font(.subheadline).multilineTextAlignment(.center)
                    if !session.lastReadText.isEmpty {
                        Text("Camera reads: \(session.lastReadText)").font(.caption).foregroundStyle(Color(hex: 0xC9CDD3)).lineLimit(2)
                    }
                }
                .foregroundStyle(.white)
                .padding(12)
                .frame(maxWidth: .infinity)
                .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 14))
                Spacer()
                HStack {
                    Button("Pick room manually") { showRoomPicker = true }
                        .buttonStyle(PrimaryButtonStyle())
                    Button(session.startRoom == nil ? "Cancel" : "Back") {
                        if session.startRoom == nil { dismiss() } else { session.cancelRescan() }
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
                .padding(12)
                .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 14))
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
            if case .stairs(let toFloor, let goingDown) = session.phase { stairsCard(toFloor: toFloor, goingDown: goingDown) }
        }
    }

    /// Paused between floors: take the stairs; the barometer continues automatically on the new floor.
    private func stairsCard(toFloor: String, goingDown: Bool) -> some View {
        VStack(spacing: 12) {
            Image(systemName: goingDown ? "figure.stairs" : "figure.stairs")
                .font(.system(size: 64)).foregroundStyle(Color.umdGold)
                .scaleEffect(x: goingDown ? -1 : 1, y: 1)
            Text("Take the stairs \(goingDown ? "down" : "up") to \(toFloor)")
                .font(.title2.bold()).foregroundStyle(.white).multilineTextAlignment(.center)
            Text("Navigation is paused. It continues automatically when you reach \(toFloor).")
                .font(.subheadline).foregroundStyle(Color(hex: 0xC9CDD3)).multilineTextAlignment(.center)
            Button("I'm on \(toFloor)") { session.finishStairs() }.buttonStyle(PrimaryButtonStyle())
        }
        .padding(20)
        .background(Color(hex: 0x111111), in: RoundedRectangle(cornerRadius: 18))
        .padding(30)
    }

    /// Google Maps-style instruction card: turn icon, distance to the turn, instruction, total remaining.
    private var banner: some View {
        VStack(spacing: 4) {
            HStack(spacing: 14) {
                Image(systemName: session.phase == .arrived ? "checkmark.circle.fill" : Self.icon(session.maneuverKind))
                    .font(.system(size: 34, weight: .bold))
                    .frame(width: 48, height: 48)
                    .foregroundStyle(Color.umdGold)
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
            .foregroundStyle(Color(hex: 0xC9CDD3))
            if let legs = session.legLabel {
                Text(legs).font(.caption.bold().monospaced()).foregroundStyle(Color(hex: 0xC9CDD3))
            }
            if let toast = session.toast { Text(toast).font(.caption.bold()).foregroundStyle(Color.umdGold) }
        }
        .padding(14)
        .background(Color.black.opacity(0.9), in: RoundedRectangle(cornerRadius: 16))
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
                Text(session.debugText).font(.system(size: 9).monospaced()).foregroundStyle(Color(hex: 0x8A8F98))
            }
            Spacer()
            VStack(spacing: 8) {
                if !follow {
                    Button { follow = true } label: { Image(systemName: "location.fill").frame(width: 40, height: 40) }
                        .foregroundStyle(Color.umdGold)
                        .background(Color.black.opacity(0.85), in: Circle())
                        .accessibilityLabel("Recenter")
                }
                Button { headingUp.toggle() } label: {
                    Image(systemName: headingUp ? "location.north.line.fill" : "location.north.fill").frame(width: 40, height: 40)
                }
                .foregroundStyle(.white)
                .background(Color.black.opacity(0.85), in: Circle())
                .accessibilityLabel(headingUp ? "Switch to north up" : "Switch to route up")
            }
        }
    }

    private var bottomBar: some View {
        HStack {
            if session.phase == .navigating {
                Button("Rescan sign") { session.rescan() }.buttonStyle(SecondaryButtonStyle())
                Button("I'm at…") { showRoomPicker = true }
                    .buttonStyle(SecondaryButtonStyle())
                    .accessibilityLabel("Set my current room")
            }
            Button(session.phase == .arrived ? "Done" : "End") { dismiss() }.buttonStyle(PrimaryButtonStyle())
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 14))
    }

    private var arrivedCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 64)).foregroundStyle(Color.umdGold)
            Text("You've arrived at \(session.destination.roomNumber)").font(.title2.bold()).foregroundStyle(.white).multilineTextAlignment(.center)
            Button("Done") { dismiss() }.buttonStyle(PrimaryButtonStyle())
            Button("Not here yet? Set my room") { showRoomPicker = true }.buttonStyle(SecondaryButtonStyle())
        }
        .padding(20)
        .background(Color(hex: 0x111111), in: RoundedRectangle(cornerRadius: 18))
        .padding(30)
    }
}

/// UMD red primary action, white text.
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline).foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Color.umdRed.opacity(configuration.isPressed ? 0.75 : 1), in: Capsule())
    }
}

/// Dark gray secondary action, white text.
struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Color(hex: configuration.isPressed ? 0x4A4D54 : 0x2C2E33), in: Capsule())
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

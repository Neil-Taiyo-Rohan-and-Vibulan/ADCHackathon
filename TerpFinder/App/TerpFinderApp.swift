import SwiftUI
import TerpFinderCore

@main
struct TerpFinderApp: App {
    var body: some Scene {
        WindowGroup {
            HomeView()
                .tint(Color.terpRed)
        }
    }
}

extension Color {
    /// Maryland-inspired red (no official logos/marks used).
    static let terpRed = Color(red: 0.89, green: 0.10, blue: 0.22)
}

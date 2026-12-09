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
    /// Maryland-inspired palette (no official logos/marks used).
    static let umdRed = Color(red: 226 / 255, green: 24 / 255, blue: 51 / 255)    // #E21833
    static let umdGold = Color(red: 1.0, green: 210 / 255, blue: 0)               // #FFD200
    static let terpRed = umdRed

    /// Build a colour from 0xRRGGBB.
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

import SwiftUI

/// The pendant's palette (docs/APP_SPEC.md > Look and feel).
extension Color {
    static let pText = Color(hex: 0xF2F2F2)
    static let pSecondary = Color(hex: 0xB4B4BA)
    static let pTertiary = Color(hex: 0x9A9AA0)
    static let pHairline = Color(hex: 0x222226)
    static let pCard = Color(hex: 0x1C1C20)
    static let pAccent = Color(hex: 0x2F6FE0)
    static let pLink = Color(hex: 0x6FA3FF)
    static let pGreen = Color(hex: 0x3DDC84)
    static let pAmber = Color(hex: 0xFFBB3D)
    /// The second and third timer arcs, so they read apart from the first.
    static let pAmberDeep = Color(hex: 0xC98A22)
    static let pTeal = Color(hex: 0x39D9C8)
    /// Ring ticks, and the empty part of a ring.
    static let pTick = Color(hex: 0x4A4A52)
    static let pTrack = Color(hex: 0x2A2A30)

    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

enum Theme {
    static let corner: CGFloat = 20
    static let spacing: CGFloat = 16
}

extension View {
    /// Black screen background used everywhere.
    func pendantBackground() -> some View {
        background(Color.black.ignoresSafeArea())
    }
}

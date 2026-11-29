import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

enum Ink {
    static let bg = Color(hex: 0x080A12)
    static let surface = Color(hex: 0x151A2B)
    static let text = Color(hex: 0xEEF0F8)
    static let dim = Color(hex: 0x9298AE)
    static let faded = Color(hex: 0x5B6176)
    static let accent = Color(hex: 0x6E7BFF)
    static let line = Color.white.opacity(0.07)
}

enum Glow {
    static let sleep = LinearGradient(
        colors: [Color(hex: 0x5566FF), Color(hex: 0xA46BFF)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    static let dawn = LinearGradient(
        colors: [Color(hex: 0xFF9C6B), Color(hex: 0xFFD9A0)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

enum StageInk {
    static func color(_ kind: StageKind) -> Color {
        switch kind {
        case .deep: return Color(hex: 0x35409F)
        case .core: return Color(hex: 0x6E7BFF)
        case .rem: return Color(hex: 0xA46BFF)
        case .awake: return Color(hex: 0xFFB07A)
        case .unspecified: return Color(hex: 0x8C95C4)
        }
    }
}

struct NightSky: View {
    var body: some View {
        LinearGradient(
            colors: [Color(hex: 0x0D1329), Ink.bg, Color(hex: 0x05060B)],
            startPoint: .top,
            endPoint: .bottom
        )
        .overlay(alignment: .top) {
            RadialGradient(
                colors: [Color(hex: 0x2B3A7C).opacity(0.5), .clear],
                center: .top,
                startRadius: 0,
                endRadius: 430
            )
            .frame(height: 480)
        }
        .ignoresSafeArea()
    }
}

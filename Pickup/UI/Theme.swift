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
    static let bg = Color(hex: Palette.bg)
    static let surface = Color(hex: Palette.surface)
    static let text = Color(hex: Palette.text)
    static let dim = Color(hex: Palette.dim)
    static let faded = Color(hex: Palette.faded)
    static let accent = Color(hex: Palette.accent)
    static let onAccent = Color(hex: Palette.onAccent)
    static let positive = Color(hex: Palette.positive)
    static let warning = Color(hex: Palette.warning)
    static let danger = Color(hex: Palette.danger)
    static let line = Color.white.opacity(0.07)
    /// The fill of a control that is not the main one. Light enough to read as
    /// a button on a card as well as on the sky.
    static let control = Color.white.opacity(0.1)
}

enum Glow {
    static let sleep = LinearGradient(
        colors: [Color(hex: Palette.sleepStart), Color(hex: Palette.sleepEnd)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    static let dawn = LinearGradient(
        colors: [Color(hex: Palette.dawnStart), Color(hex: Palette.dawnEnd)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

enum StageInk {
    static func color(_ kind: StageKind) -> Color {
        switch kind {
        case .deep: return Color(hex: Palette.deep)
        case .core: return Color(hex: Palette.core)
        case .rem: return Color(hex: Palette.rem)
        case .awake: return Color(hex: Palette.awake)
        case .unspecified: return Color(hex: Palette.unspecified)
        }
    }
}

/// The colours a plotted session is drawn in, shared by the timeline and its
/// key so a bar and its label can never drift apart.
enum SleepTint {
    static let full = Color(hex: 0x6E7BFF)
    static let slight = Color(hex: 0x9A7BFF)
    static let short = Color(hex: 0xFF8A6B)
    static let nap = Color(hex: 0xFFC46B)
}

/// Every size is a text style, so nothing stays fixed when the reader asks for
/// larger type. `ringSize` and `sheetSize` are scaled metrics, set by their views.
extension Font {
    static let pickupDisplay = Font.system(.largeTitle, design: .rounded, weight: .semibold)
    static let pickupTitle = Font.system(.title2, design: .rounded, weight: .semibold)
    static let pickupValue = Font.system(.title3, design: .rounded, weight: .semibold)
    static let pickupBody = Font.system(.body, design: .rounded, weight: .semibold)
    static let pickupHeadline = Font.system(.callout, design: .rounded, weight: .semibold)
    static let pickupLabel = Font.system(.subheadline, design: .rounded, weight: .medium)
    static let pickupFootnote = Font.system(.footnote, design: .rounded, weight: .medium)
    static let pickupCaption = Font.system(.caption, design: .rounded, weight: .medium)
    static let pickupMicro = Font.system(.caption2, design: .rounded, weight: .bold)
}

extension View {
    /// Fades content out before it reaches the clock and the battery, which a
    /// scrolled screen would otherwise run into.
    func clearOfStatusBar() -> some View {
        mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: 10)
                Color.black
            }
        }
    }
}

struct NightSky: View {
    var body: some View {
        LinearGradient(
            colors: [Color(hex: Palette.skyTop), Ink.bg, Color(hex: Palette.skyBottom)],
            startPoint: .top,
            endPoint: .bottom
        )
        .overlay(alignment: .top) {
            RadialGradient(
                colors: [Color(hex: Palette.glow).opacity(0.5), .clear],
                center: .top,
                startRadius: 0,
                endRadius: 430
            )
            .frame(height: 480)
        }
        .ignoresSafeArea()
    }
}

import Foundation

/// Every colour the app paints, as the literal values the UI uses. Tests
/// compute contrast from these numbers, so a colour cannot drift from its
/// measured ratio.
enum Palette {
    static let bg: UInt32 = 0x080A12
    static let surface: UInt32 = 0x151A2B
    static let text: UInt32 = 0xEEF0F8
    static let dim: UInt32 = 0x9298AE
    static let faded: UInt32 = 0x82889C
    static let accent: UInt32 = 0x6E7BFF

    /// Label colour on the gradient buttons.
    static let onAccent: UInt32 = 0x080A12
    static let dawnInk: UInt32 = 0x231404

    static let sleepStart: UInt32 = 0x5A6BFF
    static let sleepEnd: UInt32 = 0xA46BFF
    static let dawnStart: UInt32 = 0xFF9C6B
    static let dawnEnd: UInt32 = 0xFFD9A0

    static let positive: UInt32 = 0x5FE3B0
    static let warning: UInt32 = 0xFF9C6B
    static let danger: UInt32 = 0xFF7E7E

    static let skyTop: UInt32 = 0x0D1329
    static let skyBottom: UInt32 = 0x05060B
    static let glow: UInt32 = 0x2B3A7C

    static let deep: UInt32 = 0x35409F
    static let core: UInt32 = 0x6E7BFF
    static let rem: UInt32 = 0xA46BFF
    static let awake: UInt32 = 0xFFB07A
    static let unspecified: UInt32 = 0x8C95C4
}

/// WCAG 2.1 contrast, so legibility is a number rather than an opinion.
enum Contrast {
    static func ratio(_ a: UInt32, _ b: UInt32) -> Double {
        let first = luminance(a)
        let second = luminance(b)
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    private static func luminance(_ hex: UInt32) -> Double {
        let red = channel((hex >> 16) & 0xFF)
        let green = channel((hex >> 8) & 0xFF)
        let blue = channel(hex & 0xFF)
        return 0.2126 * red + 0.7152 * green + 0.0722 * blue
    }

    private static func channel(_ value: UInt32) -> Double {
        let unit = Double(value) / 255
        return unit <= 0.04045 ? unit / 12.92 : pow((unit + 0.055) / 1.055, 2.4)
    }
}

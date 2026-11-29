import CoreGraphics

/// Sizes that the design depends on, kept here so they can be checked.
enum Layout {
    /// Apple's minimum comfortable touch target.
    static let minTarget: CGFloat = 44
    /// Standard row height; rows grow past this with larger text.
    static let rowHeight: CGFloat = 54
}

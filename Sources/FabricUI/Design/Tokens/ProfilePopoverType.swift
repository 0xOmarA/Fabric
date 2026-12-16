internal import AppKit
internal import FabricTextLayout

/// The name, user ID and identity glyphs in the §3.13.3 profile popover.
@MainActor
enum ProfilePopoverType {
    /// The 15 pt black name.
    static var name: NSFont { FabricFont.font(size: 15, weight: .black, design: .standard) }
    /// The 12 pt user ID.
    static var userID: NSFont { FabricFont.font(size: 12, weight: .regular, design: .standard) }
    /// The emoji in the status line.
    static let statusEmoji: CGFloat = 17
    /// The verified seal inline with the name.
    static let sealSide: CGFloat = 13
    /// The seal's offset from the baseline.
    static let sealBaseline: CGFloat = -2
    /// The presence mark after the name.
    static let presenceSide: CGFloat = 10
    /// The gap before the mark.
    static let presenceGap: CGFloat = 5.5
    /// The presence mark's offset from the text baseline.
    static let presenceBaseline: CGFloat = 0
}

package import Foundation

/// The measured sticker picker placement and grid (DESIGN C57).
nonisolated package enum ComposerStickerMetrics {
    /// Standard window picker width.
    package static let width: CGFloat = 344
    /// Standard closed picker height.
    package static let height: CGFloat = 420
    /// The horizontal margin in the containing pane.
    package static let paneInset: CGFloat = 16
    /// The gap above the native Add action.
    package static let anchorGap: CGFloat = 8
    /// The vertical margin against the containing pane.
    package static let topInset: CGFloat = 8
    /// The selectable sticker target.
    package static let cell: CGFloat = 76
    /// The maximum image side in one target.
    package static let sticker: CGFloat = 68
    /// The standard picker has four columns.
    package static let columns = 4
    /// Below this many rows the disclosure scrolls before the grid gives up space.
    package static let protectedRows: CGFloat = 2
}

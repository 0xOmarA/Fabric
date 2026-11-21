package import Foundation

/// The 48 pt reply band's measured C56 geometry and typography.
nonisolated package enum ComposerReplyMetrics {
    /// The whole band, including its rule.
    package static let height: CGFloat = 48
    /// The leading context icon's slot and image size.
    package static let iconSide: CGFloat = 16
    /// The symbol within the context icon slot.
    package static let glyphSide: CGFloat = 14
    /// The visible cancel action.
    package static let closeSide: CGFloat = 24
    /// Gaps between text, thumbnail and controls.
    package static let gap: CGFloat = 8
    /// The reply context's title and excerpt line heights.
    package static let lineHeight: CGFloat = 17
    /// The reply context's title uses regular text with a semibold name.
    package static let titleSize: CGFloat = 12.5
    /// The square media preview beside the excerpt.
    package static let thumbnailSide: CGFloat = 28
    /// The rounded media preview corners.
    package static let thumbnailRadius: CGFloat = 4
}

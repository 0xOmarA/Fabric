package import Foundation

/// Measured text actions in the composer replacement bar and the in-place editor (DESIGN C60 and C61).
nonisolated package enum ComposerTextActionMetrics {
    /// Both the bar and the editor use the compact height.
    package static let height: CGFloat = 28
    /// The replacement bar's capsule padding.
    package static let capsulePadding: CGFloat = 14
    /// The inset of text on the edit actions.
    package static let editPadding: CGFloat = 12
    /// Edit actions stay wide enough to be distinct even for short translations.
    package static let editMinimumWidth: CGFloat = 56
    /// The radius of Save and Cancel.
    package static let editRadius: CGFloat = 4
    /// Compact action title font size.
    package static let titleSize: CGFloat = 13
    /// Disabled Save retains a visible, less prominent plate.
    package static let disabledOpacity: CGFloat = 0.5
}

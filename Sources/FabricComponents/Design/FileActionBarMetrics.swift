package import AppKit

/// The shared C51 measurements used in the Files tab.
nonisolated package enum FileActionBarMetrics {
    /// Bar height.
    static let height: CGFloat = 40
    /// Each native button's hit target.
    static let cellSide: CGFloat = 32
    /// The surrounding measure.
    static let inset = (height - cellSide) / 2
    /// The outline width.
    static let edge: CGFloat = 1
    /// The glass corner.
    static let radius: CGFloat = 6
    /// The face within each action's hit target.
    static let cellInset: CGFloat = 2
    /// The corner of the hover and pressed face.
    static let cellRadius: CGFloat = 6
    /// The symbol measure on each action.
    package static let glyphSize: CGFloat = 15
}

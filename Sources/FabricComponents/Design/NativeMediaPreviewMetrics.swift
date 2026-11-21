internal import AppKit

/// Initial native media window rectangles and the document waiting indicator.
nonisolated enum NativeMediaPreviewMetrics {
    /// Initial standalone playback content.
    static let playback = CGSize(width: 640, height: 400)
    /// Initial Quick Look content (DESIGN 3.26.2).
    static let document = CGSize(width: 720, height: 540)
    /// The small AppKit waiting indicator.
    static let progressSide: CGFloat = 16
}

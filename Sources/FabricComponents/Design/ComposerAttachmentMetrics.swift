package import Foundation

/// Attachment remove target geometry from DESIGN C56.
nonisolated package enum ComposerAttachmentMetrics {
    /// The visible glyph and the hit target use the same side.
    package static let removeSide: CGFloat = 20
    /// The parts of the target above and after the chip.
    package static let removeOverlap: CGFloat = 6
}

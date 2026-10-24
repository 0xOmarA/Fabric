package import AppKit

/// The space an AppKit text field keeps between each side of its frame and its text (its cell's line fragment padding,
/// drawn the same by the label fast path). Hand layouts that place a field's text at a measured position, such as a
/// bubble's 12 pt inset or the new-messages capsule's even padding, put the frame this far outside the text, and size it
/// from `fittingSize`, which includes it, never from `intrinsicContentSize`, which can leave it out and clip the last
/// letters (W14.1's probe, 2026-10-23).
nonisolated package enum TextFieldPadding {
    /// The padding on each side, in points.
    package static let horizontal: CGFloat = 2

    /// The field frame that draws text whose lines occupy `text`.
    package static func frame(around text: CGRect) -> CGRect {
        text.insetBy(dx: -horizontal, dy: 0)
    }
}

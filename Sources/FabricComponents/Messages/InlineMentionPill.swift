package import AppKit

/// The rounded shape of a named mention, shared by transcript decorations and Activity.
package enum InlineMentionPill {
    /// The measured inline corner radius.
    nonisolated private static let radius: CGFloat = 3
    /// Paints the body with the caller's resolved fill.
    nonisolated package static func fill(in rect: CGRect) {
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }
}

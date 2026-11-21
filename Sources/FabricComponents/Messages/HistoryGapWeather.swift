package import AppKit

/// The muted reason and separate retry in a failed transcript gap (DESIGN 3.21.1, 3.31.4).
nonisolated package struct HistoryGapWeather: Equatable, Sendable {
    /// The existing gap capsule height.
    package static let height: CGFloat = 24
    /// The outline weather glyph (DESIGN 3.21.1).
    package static let symbolSide: CGFloat = 13
    /// The full target's horizontal margin in the capsule.
    private static let padding: CGFloat = 12
    /// The space on the reason's leading side.
    private static let symbolGap: CGFloat = 6
    /// The gap from the reason to the remedy.
    private static let actionGap: CGFloat = 8
    /// The reason's native text box.
    private static let lineHeight: CGFloat = 18
    /// The native control's horizontal measurement allowance.
    private static let controlAllowance: CGFloat = 4

    /// The capsule containing the three measured parts.
    package let pill: CGRect
    /// The warning symbol's position.
    package let warning: CGRect
    /// The grey reason, measured independently of the button.
    package let reason: CGRect
    /// The only interactive control.
    package let retry: CGRect

    /// Allocates the remedy first and gives the explanation the width still available.
    package init(in bounds: CGRect, reasonWidth: CGFloat, actionWidth: CGFloat) {
        let fixed = 2 * Self.padding + Self.symbolSide + Self.symbolGap + Self.actionGap
        let action = min(actionWidth + Self.controlAllowance, max(bounds.width - fixed, 0))
        let available = max(bounds.width - fixed - action, 0)
        let words = min(reasonWidth, available)
        let width = min(fixed + words + action, bounds.width)
        let top = (bounds.midY - Self.height / 2).rounded()
        let left = (bounds.midX - width / 2).rounded()
        let midY = top + Self.height / 2
        pill = CGRect(x: left, y: top, width: width, height: Self.height)
        warning = CGRect(
            x: left + Self.padding, y: midY - Self.symbolSide / 2, width: Self.symbolSide, height: Self.symbolSide)
        reason = CGRect(x: warning.maxX + Self.symbolGap, y: midY - Self.lineHeight / 2, width: words, height: Self.lineHeight)
        retry = CGRect(x: reason.maxX + Self.actionGap, y: top, width: action, height: Self.height)
    }
}

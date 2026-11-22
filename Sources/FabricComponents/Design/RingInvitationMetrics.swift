package import AppKit

/// The measured incoming-call invitation card from DESIGN 3.25.3.
nonisolated package enum RingInvitationMetrics {
    /// Outer card geometry.
    package static let size = CGSize(width: 244, height: 124)
    /// Card corner radius.
    package static let radius: CGFloat = 8
    /// Leading and top card inset.
    static let padding: CGFloat = 12
    /// Caller portrait size.
    package static let avatarSide: CGFloat = 20
    /// Optical offset of the portrait within the text inset.
    static let avatarOffset: CGFloat = 2
    /// Separation after the inline portrait.
    static let avatarGap: CGFloat = 6
    /// Invitation type size.
    package static let typeSize: CGFloat = 15
    /// Maximum number of lines in the invitation.
    static let lineCount = 2
    /// The label's vertical clearance around the measured invitation lines.
    static let textVerticalPadding: CGFloat = 2
    /// The native label's horizontal inset on each side.
    static let textSidePadding: CGFloat = 2
    /// Height of a response button.
    static let buttonHeight: CGFloat = 34
    /// Minimum width of a response button.
    static let buttonWidth: CGFloat = 72
    /// Bottom and trailing response inset.
    static let buttonInset: CGFloat = 16
    /// Space between responses.
    static let buttonGap: CGFloat = 8
    /// The panel's separation from another ring and the list-pane foot.
    package static let anchorGap: CGFloat = 8
    /// The screen fallback's separation from the visible edges.
    package static let screenInset: CGFloat = 16

    /// Distance the card travels up from its resting anchor on entry.
    private static let slideDistance: CGFloat = 12

    /// Reduce Motion fades in at the anchor without moving the card.
    package static func entryOffset(reducingMotion: Bool) -> CGFloat {
        reducingMotion ? 0 : -slideDistance
    }

    /// Stacks the first column above the existing card anchor, filling another column when necessary.
    package static func stackOffset(slot: Int, height: CGFloat, towardLeading: Bool) -> CGPoint {
        let pitch = size.height + anchorGap
        let rows = max(1, Int((height + anchorGap) / pitch))
        let column = CGFloat(slot / rows)
        let row = CGFloat(slot % rows)
        return CGPoint(x: (towardLeading ? -1 : 1) * column * (size.width + anchorGap), y: row * pitch)
    }
}

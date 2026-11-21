package import Foundation

/// Shares the compact invitation's text lane between the room name and the inviter.
nonisolated package struct SidebarInvitationText {
    /// The name has first claim on the lane.
    package let nameWidth: CGFloat
    /// The inviter goes after the name, with tail truncation when needed.
    package let inviterWidth: CGFloat
    /// At least one string needs its full text on the detail surface.
    package let isTruncated: Bool

    /// The lane excludes the room glyph, unread dot and any other trailing marks.
    package init(name: CGFloat, inviter: CGFloat, gap: CGFloat, available: CGFloat) {
        // On a 260 pt list this leaves about 140 pt for the room name, after the row's marks.
        let roomShare = (available * 0.8).rounded(.down)
        let withFullInviter = available - gap - inviter
        let shortInviterWidth = min(inviter, 18)
        let keepsWholeName = name + gap + shortInviterWidth <= available
        nameWidth = keepsWholeName ? name : min(name, max(roomShare, withFullInviter))
        inviterWidth = min(inviter, max(available - nameWidth - gap, 0))
        isTruncated = nameWidth < name || inviterWidth < inviter
    }
}

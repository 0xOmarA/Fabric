import AppKit
import FabricStrings
@testable import FabricUI
import Testing

/// A pending invitation by email in the Members tab (DESIGN 3.13.5).
@MainActor
@Suite
struct PendingInviteRowTests {
    /// At the panel's narrowest, 320 pt, an invitation the account may cancel shows its address and who sent it whole,
    /// as one it may not cancel does: its action is a × named for VoiceOver and on hover, not a word that takes the
    /// room (N28M-25: a 95 pt Revoke cut "pat@example.…" and "Pending · Invited…").
    @Test func aCancellableInvitationReadsWholeAtTheNarrowestPanel() throws {
        // Arrange
        let invite = DetailsPendingInvite(token: "t1", name: "pat@example.com", revocable: true, inviter: "Mo Moderator")
        let cell = DetailsPendingInviteCell(invite: invite) {}
        cell.frame = CGRect(x: 0, y: 0, width: 320, height: cell.frame.height)

        // Act
        cell.layoutSubtreeIfNeeded()
        let labels = Self.descendants(of: cell).compactMap { $0 as? NSTextField }.filter { !$0.isHidden && !$0.stringValue.isEmpty }
        let cut = labels.filter { $0.frame.width + 0.5 < $0.intrinsicContentSize.width }.map { "\($0.stringValue): \($0.frame.width) of \($0.intrinsicContentSize.width)" }

        // Assert
        #expect(labels.count >= 2, "\(labels.map(\.stringValue))")
        #expect(cut.isEmpty, "cut at 320 pt: \(cut)")
        #expect(cell.revoke.accessibilityLabel() == L10n.detailsRevokeInviteOf(name: "pat@example.com"))
        #expect(cell.revoke.fittingWidth > 0 && cell.revoke.fittingWidth <= 40, "the action takes \(cell.revoke.fittingWidth) pt of the row")
    }

    /// Every view under `root`.
    static func descendants(of root: NSView) -> [NSView] {
        root.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}

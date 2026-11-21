import AppKit
import FabricAppRole
import FabricComponents
import Testing

/// The bar in the composer's place ([C60]): its height follows its caption, and its buttons sit on the trailing side
/// with Decline before the forward action.
@MainActor
struct RoomStandingBarTests {
    /// The invite bar is 44 pt with its caption 12 pt in and Decline then Accept on the trailing side, 8 pt apart and
    /// 12 pt from the edge, centred in the bar; a caption that wraps beside its button makes the bar 64 pt; a bar with
    /// no button centres its line and hides both buttons.
    @Test func barIs44Or64PointsWithDeclineBeforeAccept() {
        // Arrange
        let bar = RoomStandingBar(actions: RoomStandingActions(accept: { _ in }, decline: {}))
        bar.show(StandingBarContent(line: AppCopy.invitedLine, buttons: [.accept, .decline]))

        // Act
        let invite = bar.barHeight(forWidth: 868)
        bar.frame = CGRect(x: 0, y: 0, width: 868, height: invite)
        bar.layoutSubtreeIfNeeded()
        let line = bar.line.frame
        let decline = bar.declineButton.frame
        let accept = bar.acceptButton.frame
        bar.show(StandingBarContent(line: String(repeating: "This room doesn't allow guests to join it. ", count: 4), buttons: [.decline]))
        let wrapped = bar.barHeight(forWidth: 400)
        bar.show(StandingBarContent(line: "You left this room.", buttons: []))
        let left = bar.barHeight(forWidth: 868)

        // Assert
        #expect(invite == 44)
        #expect(line.minX == 12)
        #expect(line.maxX <= decline.minX - 8)
        #expect(abs(accept.maxX - (868 - 12)) < 0.01)
        #expect(abs(decline.maxX - (accept.minX - 8)) < 0.01)
        #expect(decline.midY == 22 && accept.midY == 22)
        #expect(wrapped == 64)
        #expect(left == 44)
        #expect(bar.line.alignment == .center)
        #expect(bar.acceptButton.isHidden && bar.declineButton.isHidden)
    }
}

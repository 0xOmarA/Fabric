import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricSync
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

    /// In a narrow window an invitation's words take the bar's whole width and its buttons a row under them, so the
    /// inviter's address never breaks mid-word in a column squeezed beside Decline, Block… and Accept (V2N-15, V1N-9:
    /// "@maker:example.or" / "g) invited you" in a 125 to 250 pt column at 760 x 480); a wide bar keeps them side by side.
    @Test func aNarrowInvitationBarPutsItsButtonsUnderItsWords() throws {
        // Arrange
        let bar = RoomStandingBar(actions: RoomStandingActions(accept: { _ in }, decline: {}))
        let maker = try UserId("@maker:example.org")
        let caption = InvitationCaption(inviter: InviterName(user: maker, name: UserText("Field Maker")), resembles: nil, firstContact: false)
        bar.show(StandingBarContent(invitation: caption, buttons: [.accept, .decline, .block]))
        func laidOut(_ width: CGFloat) -> (line: CGRect, buttons: [CGRect]) {
            bar.frame = CGRect(x: 0, y: 0, width: width, height: bar.barHeight(forWidth: width))
            bar.layoutSubtreeIfNeeded()
            return (bar.line.frame, [bar.declineButton.frame, bar.blockButton.frame, bar.acceptButton.frame])
        }

        // Act
        let narrow = laidOut(500)
        let wide = laidOut(868)

        // Assert
        #expect(narrow.line.width >= 500 - 2 * 12 - 1, "\(narrow.line)")
        #expect(narrow.buttons.allSatisfy { !$0.intersects(narrow.line) }, "\(narrow)")
        #expect(wide.buttons.allSatisfy { $0.minX >= wide.line.maxX }, "\(wide)")
    }

    /// Banned history offers only cleanup, and a departed member can only take a permitted route back.
    @Test func heldHistoryUsesItsCurrentMembershipActions() throws {
        // Arrange
        let exit = DepartureLine(departure: .left, removerName: nil)
        let resident = try UserId("@host:example.org")
        let removal = DepartureLine(departure: .removed(by: resident, reason: nil), removerName: nil)
        let bar = RoomStandingBar(actions: RoomStandingActions(accept: { _ in }, decline: {}))

        // Act
        let banned = RoomStandingBar.content(of: .banned, canForget: true)
        let localDrop = RoomStandingBar.content(of: .banned, canForget: false)
        let departed = RoomStandingBar.content(of: .left(exit, reentry: .rejoin), canForget: true)
        let removed = RoomStandingBar.content(of: .left(removal, reentry: .askToJoin), canForget: false)
        let pending = RoomStandingBar.content(of: .requestPending)
        guard case .bar(let ban) = banned else {
            Issue.record("A known ban must replace the composer.")
            return
        }
        bar.show(ban)

        // Assert
        #expect(ban.line == "You were banned from this conversation" && ban.buttons == [.forget])
        #expect(localDrop == .bar(.init(line: ban.line, buttons: [.removeFromList])))
        #expect(departed == .bar(.init(line: "You left this conversation.", buttons: [.forget, .rejoin])))
        #expect(removed == .bar(.init(line: "@host:example.org removed you.", buttons: [.removeFromList, .askToJoin])))
        #expect(pending == .bar(.init(line: "Request sent", buttons: [.cancelRequest], pending: true)))
        #expect(bar.barHeight(forWidth: 700) == 44 && bar.acceptButton.isHidden && bar.rejoinButton.isHidden && !bar.forgetButton.isHidden)
    }

    /// A public conversation read without joining says so in place of the composer and offers Join, never Rejoin or a
    /// list action (owner 2026-11-22).
    @Test func aPublicConversationNotJoinedOffersJoin() throws {
        // Arrange
        let bar = RoomStandingBar(actions: RoomStandingActions(accept: { _ in }, decline: {}))

        // Act
        let content = RoomStandingBar.content(of: .notJoined, canForget: true)
        guard case .bar(let shown) = content else {
            Issue.record("A conversation not joined must replace the composer.")
            return
        }
        bar.show(shown)

        // Assert
        #expect(shown == .init(line: "You haven't joined this public conversation. Anyone can read it, and nobody sees that you do.", buttons: [.join]))
        #expect(!bar.joinButton.isHidden && bar.joinButton.title == "Join")
        #expect(bar.rejoinButton.isHidden && bar.forgetButton.isHidden)
    }

    /// A successor that accepts requests has a preview destination. The invite-only successor does not.
    @Test func requestOnlySuccessorOffersOnePreviewAction() throws {
        // Arrange
        let link = try SuccessorLink(
            room: RoomId("!next:example.org"), tombstoneSender: UserId("@host:example.org"), body: "", tombstone: nil, membership: .confirmedAbsent)

        // Act
        let canAsk = RoomStandingBar.replacedContent(offering: .askToJoin(link))
        let inviteOnly = RoomStandingBar.replacedContent(offering: .caption(.needsInvitation))

        // Assert
        guard case .bar(let offered) = canAsk, case .bar(let closed) = inviteOnly else {
            Issue.record("A replaced room must show its successor's standing.")
            return
        }
        #expect(offered.buttons == [.goToNewRoom] && closed.buttons.isEmpty)
        #expect(offered.line != closed.line)
    }

}

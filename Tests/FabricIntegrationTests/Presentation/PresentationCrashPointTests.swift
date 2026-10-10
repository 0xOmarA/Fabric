import FabricCore
import FabricNotify
import FabricStore
import FabricStrings
import FabricTestDoubles
import FabricTestScratch
import FabricTestScratchTesting
import Testing

/// The poster's kill points of PN 4.3 that PN-S4 and PN-S41 drive through `FabricHost`'s `crashAt`: a child process
/// started with the point armed dies there, and what it left is what the next owner or the next journal run finds.
@Suite(.scratchDirectory, .scenarioAudit)
struct PresentationCrashPointTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// A direct room.
    static let room = try! RoomId("!crash:example.org")

    /// An owner killed at `notify.afterDecisionBeforeAdd` has added nothing of the committed decision; the next owner
    /// adds it exactly once.
    @Test(.timeLimit(.minutes(3)))
    func killAfterTheDecisionBeforeTheAddLeavesOneAddToTheNextOwner() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "decision-crash")
        let center = PresentationChild.center(in: root)
        let fixture = try await PosterFixture.create(at: root, center: center)
        try await fixture.createRoom(Self.room, members: [Self.bob])
        try await fixture.sync(Self.room, [.text("$decided", from: Self.bob, "decided")])
        let identifier = try await fixture.identifier(of: try EventId("$decided"), in: Self.room)
        await fixture.release()

        // Act
        let child = try await PresentationChild.run(.reconcilerPass, root: root, crashRule: "notify.afterDecisionBeforeAdd")
        let addsAfterKill = try center.state().adds.count
        let next = try await PosterFixture.adopt(root, center: center)
        let pass = try await next.reconciler.pass()
        let state = try center.state()
        let row = try await next.row(identifier)

        // Assert
        #expect(child.wasKilled)
        #expect(!child.finished)
        #expect(addsAfterKill == 0)
        #expect(pass.added.map(\.identifier) == [identifier])
        #expect(state.adds.map(\.request.identifier) == [identifier])
        #expect(state.delivered.map(\.request.identifier) == [identifier])
        #expect(row?.state == .delivered)
        await next.release()
    }

    /// A journal run killed at `notify.afterNotificationWipeBeforeDelete` has already removed every notification of
    /// the account and kept another account's, so the kill leaves nothing of the account for the deletion to miss.
    @Test(.timeLimit(.minutes(3)))
    func killAfterTheWipeRemovalLeavesNoNotificationOfTheAccount() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "wipe-crash")
        let center = PresentationChild.center(in: root)
        let wiped = [try Self.identifier(PosterFixture.account, event: 1), try Self.identifier(PosterFixture.account, event: 2)]
        let other = try Self.identifier(PosterFixture.otherAccount, event: 3)
        let seed = RecordingPresenter(center: center, build: BuildStamp(bytes: [1]), label: "seed")
        for identifier in wiped + [other] {
            try await seed.add(Self.request(identifier))
        }

        // Act
        let child = try await PresentationChild.run(.notificationWipe, root: root, crashRule: "notify.afterNotificationWipeBeforeDelete")
        let state = try center.state()

        // Assert
        #expect(child.wasKilled)
        #expect(!child.finished)
        #expect(Set(state.removals) == Set(wiped))
        #expect(state.delivered.map(\.request.identifier) == [other])
    }

    /// An identifier of `account` for event `event` of room 1.
    static func identifier(_ account: AccountKey, event: Int64) throws -> NotificationIdentifier {
        try NotificationIdentifier.ledger(account: account, storeTag: try StoreTag("a1b2c3d4"), subject: .event(room: try RoomNid(1), event: try EventNid(event)))
    }

    /// A plain message request for `identifier`.
    static func request(_ identifier: NotificationIdentifier) -> PresenterRequest {
        PresenterRequest(
            identifier: identifier, threadIdentifier: "t", category: .message, content: RenderedNotificationText(title: "title", subtitle: nil, body: "body"),
            sound: .none, interruption: .passive, activation: ActivationURL(.healthFix(.agent)), relevance: .other, marker: .plain)
    }
}

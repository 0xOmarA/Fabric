import FabricCore
import FabricVoIP
import Testing

/// The same person calls again while their earlier invite still rings here (their app quit or crashed and its hangup
/// was lost, `InviteLiveness`): the earlier invite stops ringing, ends as expired and sends nothing, and the new one is
/// presented in its place, so Answer and Decline act on the call that is really ringing at the caller. Before, the room's
/// one session kept the dead invite and dropped the new one for good: Answer connected to nobody and the caller's second
/// call rang out.
@Suite struct RepeatedInviteTests {
    /// The room of every test.
    private let room = TestIDs.room("repeatedInvite")

    /// A second invite from Bob replaces his first: the first ends as expired, the second is presented, and Answer
    /// answers the second; nothing is sent for the first.
    @Test(.timeLimit(.minutes(1)))
    func aNewInviteFromTheSameCallerReplacesTheOneStillRinging() async throws {
        // Arrange
        let harness = SessionHarness()
        let first = CallKey(room: room, call: try CallID("first"))
        let second = CallKey(room: room, call: try CallID("second"))
        await harness.remote("m.call.invite", CallContent.invite("first", party: "BOBPARTY1"), in: room)
        let sentBefore = harness.sender.types

        // Act
        await harness.remote("m.call.invite", CallContent.invite("second", party: "BOBPARTY2"), in: room)
        let presented = await harness.registry.sessions().filter { $0.call.room == room }
        let sentForTheFirst = harness.sender.types
        await harness.registry.answer(in: room, capture: SessionHarness.capture)
        let answered = await harness.registry.sessions().filter { $0.call.room == room }

        // Assert
        #expect(presented.map(\.call) == [second])
        guard case .incoming = presented.first?.phase else {
            Issue.record("the second invite is not presented: \(presented)")
            return
        }
        #expect(await harness.registry.outcome(of: first) == .inviteExpired)
        #expect(sentForTheFirst == sentBefore)
        #expect(answered.map(\.call) == [second])
        guard case .answering = answered.first?.phase else {
            Issue.record("Answer did not answer the second invite: \(answered)")
            return
        }
    }

    /// An invite from someone else while Bob's still rings changes nothing: Bob's stays presented (one session per room).
    @Test(.timeLimit(.minutes(1)))
    func anInviteFromAnotherCallerLeavesThePresentedOneAlone() async throws {
        // Arrange
        let harness = SessionHarness()
        let bobs = CallKey(room: room, call: try CallID("bobs"))
        await harness.remote("m.call.invite", CallContent.invite("bobs", party: "BOBPARTY"), in: room)

        // Act
        await harness.remote(
            "m.call.invite", CallContent.invite("carols", party: "CAROLPARTY"), from: TestIDs.user("@carol:fabric.test"), in: room)
        let presented = await harness.registry.sessions().filter { $0.call.room == room }

        // Assert
        #expect(presented.map(\.call) == [bobs])
        #expect(await harness.registry.outcome(of: bobs) == nil)
    }
}

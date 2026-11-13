import FabricCore
import FabricVoIP
import Testing

/// The system's ring of an invite ended (the notification ledger ended it at its deadline; spec `voip_events.md`
/// "Ignore the call"): the invite still presented here ends as expired and nothing is sent, while a call already being
/// answered, or another call of the room, is left alone.
@Suite struct StopRingingTests {
    /// The room of every test.
    private let room = TestIDs.room("stopRinging")

    /// A presented invite whose ring ended is no longer presented, ends as expired, and sends no event.
    @Test func presentedInviteEndsAsExpiredAndSendsNothing() async throws {
        // Arrange
        let harness = SessionHarness()
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)
        let sentBefore = harness.sender.types

        // Act
        await harness.registry.stopRinging(CallKey(room: room, call: try CallID("c1")))

        // Assert
        #expect(await harness.phase(in: room) == nil)
        #expect(await harness.registry.outcome(of: CallKey(room: room, call: try CallID("c1"))) == .inviteExpired)
        #expect(harness.sender.types == sentBefore)
    }

    /// The end of another call's ring, and of a ring the user already answered, changes nothing.
    @Test func answeredOrOtherCallIsLeftAlone() async throws {
        // Arrange
        let harness = SessionHarness()
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)

        // Act
        await harness.registry.stopRinging(CallKey(room: room, call: try CallID("other")))
        let afterOther = await harness.phase(in: room)
        await harness.registry.answer(in: room, capture: SessionHarness.capture)
        await harness.registry.stopRinging(CallKey(room: room, call: try CallID("c1")))
        let afterAnswer = await harness.phase(in: room)

        // Assert
        guard case .incoming = afterOther else {
            Issue.record("another call's ring ended this one: \(String(describing: afterOther))")
            return
        }
        guard case .answering = afterAnswer else {
            Issue.record("an answered call was ended by its ring's end: \(String(describing: afterAnswer))")
            return
        }
    }
}

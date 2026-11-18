import FabricCore
import FabricJSON
import FabricVoIP
import Testing

/// A call event that ends the call, decrypted before the invite whose room key has not reached this Mac yet (audit
/// once-and-order-2, G4-1): the person answered on their phone, the caller hung up, or the call was rejected or answered
/// elsewhere. The registry remembers it for as long as any invite can ring, so the invite that becomes readable afterwards
/// meets it and never rings this Mac for a call that is over; an event of another call changes nothing.
@Suite struct EndedBeforeInviteTests {
    /// The room of every test.
    private let room = TestIDs.room("endedBeforeInvite")

    /// What ended the call before its invite could be read: the own user's answer from another device, the caller's
    /// hang-up, a rejection from another of the own devices, and the caller's choice of another answer.
    enum Ending: CaseIterable, CustomTestStringConvertible {
        case answeredOnAnotherDevice
        case hungUp
        case rejectedOnAnotherDevice
        case anotherAnswerSelected

        var testDescription: String {
            switch self {
            case .answeredOnAnotherDevice: "answered on another device"
            case .hungUp: "hung up"
            case .rejectedOnAnotherDevice: "rejected on another device"
            case .anotherAnswerSelected: "another answer selected"
            }
        }

        /// Delivers the event to `harness` for the call `call` in `room`.
        func deliver(_ harness: SessionHarness, call: String, in room: RoomId) async {
            switch self {
            case .answeredOnAnotherDevice:
                await harness.remote("m.call.answer", CallContent.answer(call, party: "ALICEPHONE"), from: SessionHarness.alice, in: room)
            case .hungUp:
                await harness.remote("m.call.hangup", CallContent.hangup(call, party: "BOBPARTY"), in: room)
            case .rejectedOnAnotherDevice:
                await harness.remote("m.call.reject", CallContent.reject(call, party: "ALICEPHONE"), from: SessionHarness.alice, in: room)
            case .anotherAnswerSelected:
                await harness.remote("m.call.select_answer", CallContent.selectAnswer(call, party: "BOBPARTY", selected: "ALICEPHONE"), in: room)
            }
        }
    }

    /// The event that ended the call arrives first; the invite, readable a few seconds later, never rings and sends
    /// nothing.
    @Test(arguments: Ending.allCases)
    func anInviteWhoseCallEndedBeforeItNeverRings(ending: Ending) async throws {
        // Arrange
        let harness = SessionHarness()
        await ending.deliver(harness, call: "c1", in: room)
        await harness.advance(.seconds(5))
        let sentBefore = harness.sender.types

        // Act
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room, sinceReceipt: .seconds(5))

        // Assert
        #expect(await harness.phase(in: room) == nil)
        #expect(harness.sender.types == sentBefore)
    }

    /// An event that ended ANOTHER call changes nothing: this call's invite rings.
    @Test(arguments: Ending.allCases)
    func anotherCallsEndingLeavesTheInviteRinging(ending: Ending) async throws {
        // Arrange
        let harness = SessionHarness()
        await ending.deliver(harness, call: "other", in: room)

        // Act
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)

        // Assert
        guard case .incoming = await harness.phase(in: room) else {
            Issue.record("another call's end kept this invite from ringing")
            return
        }
    }

    /// The memory is bounded by the longest ring Fabric allows (`InviteLiveness.ringCap`): long after it, the same call
    /// ID's invite is judged on its own again (here a fresh invite whose age the server reports as zero).
    @Test func theMemoryEndsWithTheLongestRing() async throws {
        // Arrange
        let harness = SessionHarness()
        await Ending.hungUp.deliver(harness, call: "c1", in: room)
        await harness.advance(InviteLiveness.ringCap + .seconds(1))

        // Act
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)

        // Assert
        guard case .incoming = await harness.phase(in: room) else {
            Issue.record("a memory past the longest ring kept an invite from ringing")
            return
        }
    }
}

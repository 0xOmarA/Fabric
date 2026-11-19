import FabricCore
import FabricProtocol
import FabricTestTime
import FabricVoIP
import Testing

/// Orders of events in which a call could stay up with nobody hearing, or end with words that are not true: an outage
/// during a change nobody answers, and a sleep through a call still being answered or connecting. Each order is forced
/// on the registry's manual clocks: the continuous one counts the Mac's sleep, the suspending one does not.
@Suite struct CallOrdersAuditTests {
    /// The room of every test.
    private let room = TestIDs.room("audit")
    /// The call of every test.
    private var call: CallKey { CallKey(room: room, call: TestIDs.call("c1")) }

    /// The connection drops and the user presses Hold during the 5 s grace; the other side, whose network is the one
    /// that went, never answers the hold. A call without any connection ends 30 s after the loss, as with no hold, not
    /// at the end of the hold's own 90 s lifetime a minute later.
    @Test func outageDuringAnUnansweredHoldEndsThirtySecondsAfterTheLoss() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.registry.deliver(.connection(.disconnected), from: ConnectedCalls.media)
        await harness.advance(.seconds(2))
        _ = await harness.registry.requestChange(.hold, in: room)

        // Act
        await harness.advance(.seconds(28))
        let outcome = await harness.registry.outcome(of: call)
        let phase = await harness.phase(in: room)

        // Assert
        #expect(outcome == .iceTimeout, "\(String(describing: phase))")
    }

    /// The user presses Join and the lid closes before the answer is sent; the Mac wakes two hours later. The call ends
    /// as slept through, not as "Fabric could not reach the server".
    @Test func answerSleptThroughEndsAsAsleep() async {
        // Arrange
        let harness = SessionHarness()
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)
        await harness.registry.answer(in: room, capture: SessionHarness.capture)

        // Act
        await harness.time.sleepMachine(for: .seconds(7_200))
        await harness.registry.fireDueTimers()
        let outcome = await harness.registry.outcome(of: call)

        // Assert
        #expect(outcome == .asleep)
    }

    /// The answer went out and the lid closed while ICE was connecting; the Mac wakes two hours later. The call ends as
    /// slept through, not as "The connection failed".
    @Test func connectingSleptThroughEndsAsAsleep() async {
        // Arrange
        let harness = SessionHarness()
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)
        await harness.registry.answer(in: room, capture: SessionHarness.capture)
        await harness.advance(.milliseconds(200))

        // Act
        await harness.time.sleepMachine(for: .seconds(7_200))
        await harness.registry.fireDueTimers()
        let outcome = await harness.registry.outcome(of: call)

        // Assert
        #expect(outcome == .asleep)
    }

    /// The connection comes back 18 s into the unanswered hold's outage: the call is not ended at the 30 s mark, and the
    /// hold waits out its own lifetime.
    @Test func holdWhoseConnectionCameBackOutlivesTheOutageLimit() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.registry.deliver(.connection(.disconnected), from: ConnectedCalls.media)
        await harness.advance(.seconds(2))
        _ = await harness.registry.requestChange(.hold, in: room)
        await harness.advance(.seconds(18))

        // Act
        await harness.registry.deliver(.connection(.connected), from: ConnectedCalls.media)
        await harness.advance(.seconds(20))
        let outcome = await harness.registry.outcome(of: call)
        let phase = await harness.phase(in: room)

        // Assert
        #expect(outcome == nil, "\(String(describing: phase))")
    }

    /// A sleep of 20 s while the answer is being made passes no deadline of the call: it is not ended at wake.
    @Test func shortSleepWhileAnsweringEndsNothing() async {
        // Arrange
        let harness = SessionHarness()
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)
        await harness.registry.answer(in: room, capture: SessionHarness.capture)

        // Act
        await harness.time.sleepMachine(for: .seconds(20))
        await harness.registry.fireDueTimers()
        let outcome = await harness.registry.outcome(of: call)

        // Assert
        #expect(outcome == nil)
    }

    /// A sleep of 20 s while ICE connects is shorter than the 30 s it has to connect: the call is not ended at wake.
    @Test func shortSleepWhileConnectingEndsNothing() async {
        // Arrange
        let harness = SessionHarness()
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)
        await harness.registry.answer(in: room, capture: SessionHarness.capture)
        await harness.advance(.milliseconds(200))

        // Act
        await harness.time.sleepMachine(for: .seconds(20))
        await harness.registry.fireDueTimers()
        let outcome = await harness.registry.outcome(of: call)

        // Assert
        #expect(outcome == nil)
    }
}

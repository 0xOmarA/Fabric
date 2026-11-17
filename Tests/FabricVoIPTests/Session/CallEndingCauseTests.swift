import FabricCore
import FabricProtocol
import FabricTestTime
import FabricVoIP
import Testing

/// Each ending names its real cause: a call the Mac slept through ends at wake as slept through, not as connected or as
/// a connection that failed later, and a call event the server refused ends as refused, not as a server Fabric could
/// not reach. Every order is forced on the registry's manual clocks: the continuous one counts the Mac's sleep, the
/// suspending one does not.
@Suite struct CallEndingCauseTests {
    /// The room of every test.
    private let room = TestIDs.room("ending")
    /// The call of every test.
    private var call: CallKey { CallKey(room: room, call: TestIDs.call("c1")) }

    /// The Mac sleeps two hours mid-call and wakes: at the wake's network change the call ends as slept through and
    /// hangs up with `ice_timeout`, before it restarts anything into a call the other side ended long ago.
    @Test func callSleptThroughEndsAtWakeAsAsleep() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        let negotiations = harness.sender.types.filter { $0 == "m.call.negotiate" }.count

        // Act
        await harness.time.sleepMachine(for: .seconds(7_200))
        await harness.registry.networkChanged()
        let outcome = await harness.registry.outcome(of: call)

        // Assert
        #expect(outcome == .asleep)
        #expect(harness.sender.submissions.last { $0.signal.eventType == "m.call.hangup" }?.signal.kind == .hangup(.iceTimeout))
        #expect(harness.sender.types.filter { $0 == "m.call.negotiate" }.count == negotiations)
        #expect(!harness.engine.operations.contains(.makeOffer(ConnectedCalls.media, .restart)))
    }

    /// The connection dropped just before the lid closed, so its 30 s limit passed during the sleep: the deadline that
    /// fires at wake still ends the call as slept through, not as a connection that failed.
    @Test func outageDeadlinePassedInSleepEndsAsAsleep() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.registry.deliver(.connection(.disconnected), from: ConnectedCalls.media)

        // Act
        await harness.time.sleepMachine(for: .seconds(600))
        await harness.registry.fireDueTimers()
        let outcome = await harness.registry.outcome(of: call)

        // Assert
        #expect(outcome == .asleep)
    }

    /// A sleep shorter than the 30 s an outage may last ends nothing: the wake's network change restarts ICE as any
    /// network change does.
    @Test func shortSleepEndsNothing() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)

        // Act
        await harness.time.sleepMachine(for: .seconds(29))
        await harness.registry.networkChanged()
        let phase = await harness.phase(in: room)

        // Assert
        #expect(await harness.registry.outcome(of: call) == nil)
        guard case .renegotiating(_, let negotiation) = phase else {
            Issue.record("expected an ICE restart, got \(String(describing: phase))")
            return
        }
        #expect(negotiation.purpose == .iceRestart)
    }

    /// A night's sleep before the call does not count against it: a call that rings, is answered and connects after the
    /// wake, with no deadline firing in between to look at the clocks, survives its first network change.
    @Test func sleepBeforeTheCallDoesNotEndIt() async {
        // Arrange
        let harness = SessionHarness()
        await harness.time.sleepMachine(for: .seconds(36_000))

        // Act
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)
        await harness.registry.answer(in: room, capture: SessionHarness.capture)
        await harness.registry.deliver(.gatheringComplete, from: ConnectedCalls.media)
        await harness.registry.deliver(.connection(.connected), from: ConnectedCalls.media)
        let connected = await harness.phase(in: room)
        await harness.registry.networkChanged()

        // Assert
        guard case .connected = connected else {
            Issue.record("the call did not connect: \(String(describing: connected))")
            return
        }
        #expect(await harness.registry.outcome(of: call) == nil)
    }

    /// The restart's `m.call.negotiate` is refused by the server (the room's power levels): the call ends as refused.
    @Test func refusedCallEventEndsAsRefused() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.registry.networkChanged()
        let restart = harness.sender.last("m.call.negotiate")

        // Act
        await restart.reporter.report(.transmitAttempted)
        await restart.reporter.report(.failed(.refused))

        // Assert
        #expect(await harness.registry.outcome(of: call) == .signallingRefused)
        #expect(harness.sender.cancelled == [call])
    }

    /// The same event the server never answered ends as a server Fabric could not reach.
    @Test func unansweredCallEventEndsAsUnreached() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.registry.networkChanged()
        let restart = harness.sender.last("m.call.negotiate")

        // Act
        await restart.reporter.report(.transmitAttempted)
        await restart.reporter.report(.failed(.unanswered))

        // Assert
        #expect(await harness.registry.outcome(of: call) == .signallingFailed)
    }

    /// The invite is held by the trust policy for Bob's changed identity: the call ends at once as waiting for that
    /// identity, sends no hangup (the policy would hold it too) and cancels what else of the call waits.
    @Test func inviteHeldForAnIdentityEndsAtOnce() async throws {
        // Arrange
        let harness = SessionHarness()
        let placed = try await harness.registry.startCall(
            in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)
        await harness.advance(.milliseconds(200))
        let invite = harness.sender.last("m.call.invite")
        let sent = harness.sender.types.count

        // Act
        await invite.reporter.report(.failed(.identityUnconfirmed))

        // Assert
        #expect(await harness.registry.outcome(of: placed) == .identityUnconfirmed)
        #expect(!harness.sender.types.dropFirst(sent).contains("m.call.hangup"))
        #expect(harness.sender.cancelled == [placed])
    }
}

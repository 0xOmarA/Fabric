import FabricCore
import FabricProtocol
import FabricVoIP
import Testing

/// Which hangup reason an ICE failure sends (spec `m.call.hangup`: `ice_failed` when no media connection could be
/// established, `ice_timeout` once media had been exchanged, "even if the ICE renegotiation itself failed"), and that a
/// failure while connecting ends the call at once (R146).
@Suite struct IceFailureReasonTests {
    /// The room of every test.
    private let room = TestIDs.room("ice")

    /// ICE failing while the answered call connects hangs up with `ice_failed` before the clock moves, and releases the
    /// media session; nothing waits for the 30 s connection timeout.
    @Test func iceFailedWhileConnectingHangsUpAtOnceWithIceFailed() async {
        // Arrange
        let harness = SessionHarness()
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)
        await harness.registry.answer(in: room, capture: SessionHarness.capture)
        await harness.advance(.milliseconds(200))

        // Act
        await harness.registry.deliver(.connection(.failed), from: ConnectedCalls.media)
        let outcome = await harness.registry.outcome(of: CallKey(room: room, call: TestIDs.call("c1")))

        // Assert
        #expect(outcome == .iceFailed)
        #expect(harness.sender.types == ["m.call.answer", "m.call.hangup"])
        #expect(harness.sender.last("m.call.hangup").signal.kind == .hangup(.iceFailed))
        #expect(harness.engine.live.isEmpty)
    }

    /// A connected call that already restarted once restarts again when ICE fails, and hangs up with `ice_timeout` once
    /// 30 s pass without a connection: media had been exchanged.
    @Test func connectedCallFailingAfterARestartRestartsAgainAndSendsIceTimeout() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.registry.deliver(.connection(.disconnected), from: ConnectedCalls.media)
        await harness.advance(.seconds(5))
        await harness.remote(
            "m.call.negotiate",
            NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "answer", sdp: NegotiationContent.sdp(audio: "sendrecv")), in: room)
        await harness.registry.deliver(.connection(.connected), from: ConnectedCalls.media)
        let recovered = await harness.phase(in: room)

        // Act
        await harness.registry.deliver(.connection(.failed), from: ConnectedCalls.media)
        let restartedAgain = await harness.phase(in: room)
        await harness.advance(.seconds(29))
        let before = await harness.registry.outcome(of: CallKey(room: room, call: TestIDs.call("c1")))
        await harness.advance(.seconds(1))
        let outcome = await harness.registry.outcome(of: CallKey(room: room, call: TestIDs.call("c1")))

        // Assert
        guard case .connected = recovered, case .renegotiating(_, let negotiation) = restartedAgain else {
            Issue.record("expected a recovered call restarting again, got \(String(describing: recovered)), \(String(describing: restartedAgain))")
            return
        }
        #expect(negotiation.purpose == .iceRestart)
        #expect(harness.engine.operations.filter { $0 == .makeOffer(ConnectedCalls.media, .restart) }.count == 2)
        #expect(before == nil)
        #expect(outcome == .iceTimeout)
        #expect(harness.sender.last("m.call.hangup").signal.kind == .hangup(.iceTimeout))
        #expect(harness.engine.live.isEmpty)
    }
}

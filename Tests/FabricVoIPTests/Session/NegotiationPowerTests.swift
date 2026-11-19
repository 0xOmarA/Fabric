import FabricCore
import FabricProtocol
import FabricVoIP
import Testing

/// A room whose power levels refuse this user `m.call.negotiate` refuses every ICE restart's offer (C-8): the call does
/// not send one. A lost connection then ends the call at once as refused, hanging up with `ice_timeout`, rather than
/// waiting out its 30 s outage behind an offer the server refuses; a network change with the connection holding keeps
/// the connection it has. Every order is forced on the registry's manual clock.
@Suite struct NegotiationPowerTests {
    /// The room of every test.
    private let room = TestIDs.room("power")
    /// The call of every test.
    private var call: CallKey { CallKey(room: room, call: TestIDs.call("c1")) }

    /// The connection drops in a room that refuses `m.call.negotiate`: when the restart is due 5 s later the call ends as
    /// refused and hangs up, and no negotiate was sent.
    @Test func lostConnectionInARoomRefusingNegotiationEndsAsRefused() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.registry.negotiationPower(.refused, in: room)
        let negotiations = harness.sender.types.filter { $0 == "m.call.negotiate" }.count
        await harness.registry.deliver(.connection(.disconnected), from: ConnectedCalls.media)

        // Act
        await harness.advance(.seconds(5))
        let outcome = await harness.registry.outcome(of: call)

        // Assert
        #expect(outcome == .signallingRefused)
        #expect(harness.sender.types.filter { $0 == "m.call.negotiate" }.count == negotiations)
        #expect(harness.sender.submissions.last { $0.signal.eventType == "m.call.hangup" }?.signal.kind == .hangup(.iceTimeout))
        #expect(!harness.engine.operations.contains(.makeOffer(ConnectedCalls.media, .restart)))
    }

    /// A network change while the connection holds, in a room that refuses `m.call.negotiate`: no restart, and the call
    /// stays connected.
    @Test func networkChangeInARoomRefusingNegotiationKeepsTheConnection() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.registry.negotiationPower(.refused, in: room)

        // Act
        await harness.registry.networkChanged()
        let phase = await harness.phase(in: room)

        // Assert
        guard case .connected = phase else {
            Issue.record("the call did not stay connected: \(String(describing: phase))")
            return
        }
        #expect(!harness.engine.operations.contains(.makeOffer(ConnectedCalls.media, .restart)))
    }

    /// The room allows negotiation again: the restart due after a lost connection is sent as before.
    @Test func roomAllowingNegotiationAgainRestarts() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.registry.negotiationPower(.refused, in: room)
        await harness.registry.negotiationPower(.allowed, in: room)
        await harness.registry.deliver(.connection(.disconnected), from: ConnectedCalls.media)

        // Act
        await harness.advance(.seconds(5))

        // Assert
        #expect(harness.engine.operations.contains(.makeOffer(ConnectedCalls.media, .restart)))
        #expect(await harness.registry.outcome(of: call) == nil)
    }
}

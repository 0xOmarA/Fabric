import FabricCore
import FabricJSON
import FabricProtocol
import FabricVoIP
import Testing

/// How a connected call recovers from network changes and lost connections: it restarts ICE at every network change and
/// after every 5 s grace, as often as they come, and ends only after 30 s without any connection. Every order is forced
/// on the registry's manual clock with the fake engine, which answers each operation before the registry call returns.
@Suite struct NetworkRecoveryTests {
    /// The room of every test.
    private let room = TestIDs.room("network")
    /// The call of every test.
    private var call: CallKey { CallKey(room: room, call: TestIDs.call("c1")) }
    /// Bob's negotiate answer.
    private let bobAnswer = NegotiationContent.negotiate(
        "c1", party: "BOBPARTY", type: "answer", sdp: NegotiationContent.sdp(audio: "sendrecv"))
    /// Bob's negotiate offer: his own ICE restart.
    private let bobOffer = NegotiationContent.negotiate(
        "c1", party: "BOBPARTY", type: "offer", sdp: NegotiationContent.sdp(audio: "sendrecv"))

    /// The restart offers the engine was asked for.
    private func restartOffers(_ harness: SessionHarness) -> Int {
        harness.engine.operations.filter { $0 == .makeOffer(ConnectedCalls.media, .restart) }.count
    }

    /// The Wi-Fi drops: 5 s later the restart's offer is made with no network (gathered on nothing) and waits for its
    /// answer. The network returns and its epoch reaches the call while the answer is awaited: nothing is offered over
    /// the top of the open offer, but once Bob's answer is applied with ICE still down, a fresh restart is offered at
    /// once, gathered on the network that is back, and the call connects on it.
    @Test func networkBackWhileARestartAwaitsItsAnswerOffersAFreshRestartOnceItIsApplied() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.registry.deliver(.connection(.disconnected), from: ConnectedCalls.media)
        await harness.advance(.seconds(5))
        let offline = restartOffers(harness)

        // Act
        await harness.advance(.seconds(3))
        await harness.registry.networkChanged()
        let whileAwaiting = restartOffers(harness)
        let marked = await harness.phase(in: room)
        await harness.remote("m.call.negotiate", bobAnswer, in: room)
        let afterAnswer = restartOffers(harness)
        let fresh = await harness.phase(in: room)
        await harness.remote("m.call.negotiate", bobAnswer, in: room)
        await harness.registry.deliver(.connection(.connected), from: ConnectedCalls.media)
        let recovered = await harness.phase(in: room)

        // Assert
        #expect(offline == 1)
        #expect(whileAwaiting == 1)
        #expect(marked.restart?.network == .changed)
        #expect(afterAnswer == 2)
        #expect(fresh.restart?.progress == .awaitingAnswer && fresh.restart?.network == .unchanged)
        #expect(recovered.isStablyConnected)
        #expect(!harness.sender.types.contains("m.call.hangup"))
    }

    /// A restart whose answer is applied while ICE is still down meets a network change: a fresh restart is offered at
    /// once.
    @Test func networkChangeAfterARestartIsAppliedOffersAFreshOneAtOnce() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.registry.deliver(.connection(.disconnected), from: ConnectedCalls.media)
        await harness.advance(.seconds(5))
        await harness.remote("m.call.negotiate", bobAnswer, in: room)
        let applied = await harness.phase(in: room)

        // Act
        await harness.registry.networkChanged()
        let restarted = await harness.phase(in: room)

        // Assert
        #expect(applied.restart?.progress == .applied)
        #expect(restartOffers(harness) == 2)
        #expect(restarted.restart?.progress == .awaitingAnswer)
    }

    /// Two outages in one call, as a laptop moving from Wi-Fi to tethering and back: each restarts ICE 5 s after the
    /// loss, each recovers, and the call goes on; nothing is hung up.
    @Test func secondOutageInOneCallRestartsAgainAndRecovers() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)

        // Act
        var recoveries: [CallSessionPhase?] = []
        for _ in 0..<2 {
            await harness.registry.deliver(.connection(.disconnected), from: ConnectedCalls.media)
            await harness.advance(.seconds(5))
            await harness.remote("m.call.negotiate", bobAnswer, in: room)
            await harness.registry.deliver(.connection(.connected), from: ConnectedCalls.media)
            recoveries.append(await harness.phase(in: room))
            await harness.advance(.seconds(60))
        }

        // Assert
        #expect(restartOffers(harness) == 2)
        let allRecovered = recoveries.allSatisfy { $0.isStablyConnected }
        #expect(allRecovered, "\(recoveries)")
        #expect(await harness.registry.outcome(of: call) == nil)
        #expect(!harness.sender.types.contains("m.call.hangup"))
    }

    /// The limit is time without a connection, not a count: network changes 8 s and 20 s into an outage each restart
    /// ICE, the call is alive 29 s after the loss, and it hangs up with `ice_timeout` at 30 s.
    @Test func outageEndsTheCallThirtySecondsAfterTheLossWhateverRestartsRan() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.registry.deliver(.connection(.disconnected), from: ConnectedCalls.media)

        // Act
        await harness.advance(.seconds(5))
        await harness.remote("m.call.negotiate", bobAnswer, in: room)
        await harness.advance(.seconds(3))
        await harness.registry.networkChanged()
        await harness.remote("m.call.negotiate", bobAnswer, in: room)
        await harness.advance(.seconds(12))
        await harness.registry.networkChanged()
        await harness.advance(.seconds(9))
        let at29 = await harness.registry.outcome(of: call)
        await harness.advance(.seconds(1))
        let at30 = await harness.registry.outcome(of: call)

        // Assert
        #expect(restartOffers(harness) == 3)
        #expect(at29 == nil)
        #expect(at30 == .iceTimeout)
        #expect(harness.sender.last("m.call.hangup").signal.kind == .hangup(.iceTimeout))
    }

    /// A network change while the connection holds (Wi-Fi to Ethernet with the old route still up) restarts ICE; when
    /// that restart has no answer 15 s later it is rolled back and the call goes on over the connection it has, instead
    /// of ending a call that works.
    @Test func restartBegunWhileTheConnectionHeldIsDroppedAndTheCallGoesOn() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.registry.networkChanged()
        let restarting = await harness.phase(in: room)

        // Act
        await harness.advance(.seconds(15))
        let after = await harness.phase(in: room)

        // Assert
        #expect(restarting.restart?.progress == .awaitingAnswer)
        #expect(after.isStablyConnected)
        #expect(harness.engine.operations.last == .rollback(ConnectedCalls.media))
        #expect(await harness.registry.outcome(of: call) == nil)
    }

    /// Bob restarts first: his offer 3 s into the outage is answered, and this device's own restart waits a further 5 s
    /// from that answer instead of meeting Bob's at the 5 s mark.
    @Test func answeringThePeersRestartPostponesThisDevicesOwn() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.registry.deliver(.connection(.disconnected), from: ConnectedCalls.media)
        await harness.advance(.seconds(3))

        // Act
        await harness.remote("m.call.negotiate", bobOffer, in: room)
        await harness.advance(.seconds(2))
        let atFive = restartOffers(harness)
        await harness.advance(.seconds(3))
        let atEight = restartOffers(harness)

        // Assert
        #expect(harness.engine.operations.contains(.answer(ConnectedCalls.media)))
        #expect(atFive == 0)
        #expect(atEight == 1)
    }

    /// A network change in a call that is still connecting, or of a version 0 peer, restarts nothing.
    @Test func networkChangeRestartsNothingWhileConnectingOrWithAVersionZeroPeer() async {
        // Arrange
        let connecting = SessionHarness()
        await connecting.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)
        await connecting.registry.answer(in: room, capture: SessionHarness.capture)
        await connecting.advance(.milliseconds(200))
        let legacy = SessionHarness()
        await ConnectedCalls.asCallee(legacy, in: room, version: 0, metadata: nil)

        // Act
        await connecting.registry.networkChanged()
        await legacy.registry.networkChanged()

        // Assert
        #expect(restartOffers(connecting) == 0)
        #expect(restartOffers(legacy) == 0)
        #expect(await legacy.phase(in: room).isStablyConnected)
    }
}

extension Optional where Wrapped == CallSessionPhase {
    /// The ICE restart the phase runs, if it renegotiates one.
    fileprivate var restart: Negotiation? {
        guard case .renegotiating(_, let negotiation) = self, negotiation.purpose == .iceRestart else {
            return nil
        }
        return negotiation
    }

    /// Whether the phase is connected with ICE connected.
    fileprivate var isStablyConnected: Bool {
        guard case .connected(_, let media) = self else {
            return false
        }
        return media.link == .stable
    }
}

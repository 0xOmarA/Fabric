import FabricCore
import FabricJSON
import FabricProtocol
import FabricVoIP
import Testing

/// Local candidates belong to the description they were gathered for, and nothing about a call that is over reaches the
/// other person but its hangup: the call's sends still waiting when it ends are cancelled first, and a reject or the
/// hangup sent on the way out is not. Orders are forced with the fake engine holding an operation in flight.
@Suite struct CandidatesAndEndingSendsTests {
    /// The room of every test.
    private let room = TestIDs.room("candidates")

    /// A host candidate numbered `index`.
    private static func candidate(_ index: Int) -> SignallingPayload<IceCandidate> {
        SignallingPayload(IceCandidate(candidate: "candidate:\(index) 1 udp 1 192.0.2.\(index) 5000 typ host", sdpMid: "0", sdpMLineIndex: 0))
    }

    /// Bob's negotiate offer.
    private static let bobOffer = NegotiationContent.negotiate(
        "c1", party: "BOBPARTY", type: "offer", sdp: NegotiationContent.sdp(audio: "sendrecv"))

    /// Every candidate line the call sent, in candidates events and embedded in negotiate descriptions.
    private static func sentCandidates(_ harness: SessionHarness) -> [String] {
        harness.sender.submissions.flatMap { submission -> [String] in
            switch submission.signal.kind {
            case .candidates(let list): list.revealForEngine().map(\.candidate)
            case .negotiate(let description, _, _):
                description.revealForEngine().sdp.split(separator: "\r\n").filter { $0.hasPrefix("a=candidate:") }.map { String($0.dropFirst(2)) }
            default: []
            }
        }
    }

    /// Bob restarts ICE long after the call's own gathering finished: the host candidate this side gathers while the
    /// engine makes the answer is embedded in the answer, not dropped.
    @Test func candidateGatheredWhileAnsweringThePeersRestartIsSent() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.registry.deliver(.gatheringComplete, from: ConnectedCalls.media)
        harness.engine.holdNext(.answer)
        let room = room
        let delivering = Task { await harness.remote("m.call.negotiate", Self.bobOffer, in: room) }
        await harness.engine.parked()

        // Act
        await harness.registry.deliver(.localCandidate(Self.candidate(7)), from: ConnectedCalls.media)
        harness.engine.releaseParked()
        await delivering.value
        await harness.advance(.milliseconds(600))

        // Assert
        #expect(Self.sentCandidates(harness).contains { $0.hasPrefix("candidate:7 ") })
    }

    /// The polite callee's own restart is being made when Bob's offer arrives: the candidate gathered for its own offer,
    /// which is given up, is sent neither in the answer to Bob nor in a candidates event after it. Bob's offer is taken
    /// before the engine finishes the offer, as the registry takes an input while an effect is in flight; handed over in
    /// a task it could lose to the finished offer, which then went out with the candidate (an offer sent before Bob's
    /// arrived, rightly carrying it) and failed the check.
    @Test func ownRestartsCandidateIsNotEmbeddedInTheAnswerToThePeer() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.registry.deliver(.gatheringComplete, from: ConnectedCalls.media)
        harness.engine.holdNext(.makeOffer)
        let registry = harness.registry
        let restarting = Task { await registry.networkChanged() }
        await harness.engine.parked()
        await harness.registry.deliver(.localCandidate(Self.candidate(8)), from: ConnectedCalls.media)

        // Act
        let room = room
        await harness.remote("m.call.negotiate", Self.bobOffer, in: room)
        harness.engine.releaseParked()
        await restarting.value
        await harness.registry.deliver(.gatheringComplete, from: ConnectedCalls.media)
        await harness.advance(.milliseconds(600))

        // Assert
        #expect(NegotiationContent.descriptionType(of: harness.sender.last("m.call.negotiate")) == .answer)
        #expect(!Self.sentCandidates(harness).contains { $0.hasPrefix("candidate:8 ") }, "\(Self.sentCandidates(harness))")
    }

    /// A restart begun while the connection held gets no answer and is rolled back after 15 s: candidates its gathering
    /// still reports afterwards belong to no description and are not sent, with or without the end marker.
    @Test func candidatesOfARolledBackOfferAreNotSent() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.registry.deliver(.gatheringComplete, from: ConnectedCalls.media)
        await harness.registry.networkChanged()
        await harness.advance(.seconds(15))
        let before = harness.sender.submissions.count

        // Act
        await harness.registry.deliver(.localCandidate(Self.candidate(9)), from: ConnectedCalls.media)
        await harness.registry.deliver(.gatheringComplete, from: ConnectedCalls.media)
        await harness.advance(.seconds(1))

        // Assert
        #expect(harness.engine.operations.contains(.rollback(ConnectedCalls.media)))
        #expect(!harness.sender.submissions.dropFirst(before).contains { $0.signal.eventType == "m.call.candidates" })
    }

    /// The restart's negotiate is still waiting to be sent when Bob hangs up: it is cancelled, and nothing is sent after.
    @Test func sendsWaitingWhenThePeerHangsUpAreCancelled() async throws {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.registry.networkChanged()
        let sent = harness.sender.log.count

        // Act
        await harness.remote("m.call.hangup", CallContent.hangup("c1", party: "BOBPARTY"), in: room)

        // Assert
        #expect(Array(harness.sender.log.dropFirst(sent)) == ["cancel"])
        #expect(harness.sender.cancelled == [CallKey(room: room, call: TestIDs.call("c1"))])
    }

    /// The call fails 30 s into an outage: what was waiting is cancelled first, then the hangup goes out.
    @Test func failedCallCancelsWhatWaitsBeforeItsHangup() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.registry.deliver(.connection(.disconnected), from: ConnectedCalls.media)
        await harness.advance(.seconds(5))

        // Act
        await harness.advance(.seconds(25))

        // Assert
        #expect(harness.sender.log.suffix(2) == ["cancel", "m.call.hangup"])
    }

    /// Declining sends the reject after the cancel of what waited, so the reject itself is never cancelled.
    @Test func declineSendsItsRejectAfterTheCancel() async {
        // Arrange
        let harness = SessionHarness()
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)

        // Act
        await harness.registry.decline(in: room)

        // Assert
        #expect(harness.sender.log == ["cancel", "m.call.reject"])
    }
}

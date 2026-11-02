import FabricCore
import FabricJSON
import FabricProtocol
import FabricVoIP
import Testing

/// Hold and resume through `m.call.negotiate` (spec `m.call.negotiate` "hold/resume", WebRTC's hold; R151, A102,
/// CR-W14-17 (2)): a local hold replaces every track by none at once and renegotiates, a remote hold is the peer's
/// already negotiated audio turning send-only or inactive, and a failed negotiation undoes the change.
@Suite struct CallHoldTests {
    /// The room of every test.
    private let room = TestIDs.room("hold")

    /// Hold Call replaces the tracks and makes an offer before anything is sent, sends it as a negotiate offer, and the
    /// call is connected and held locally once Bob answers; Resume Call restores the tracks with a second negotiate and
    /// clears the hold.
    @Test func holdSendsANegotiateOfferAndMarksTheCallHeld() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        let before = harness.engine.operations.count
        let answer = NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "answer", sdp: NegotiationContent.sdp(audio: "recvonly"))

        // Act
        let holding = await harness.registry.requestChange(.hold, in: room)
        let whileHolding = await ConnectedCalls.party(harness, in: room)?.hold
        await harness.remote("m.call.negotiate", answer, in: room)
        let held = await holding.settledOutcome()
        let heldPhase = await harness.phase(in: room)
        let resuming = await harness.registry.requestChange(.resume, in: room)
        await harness.remote("m.call.negotiate", answer, in: room)
        let resumed = await resuming.settledOutcome()
        let resumedHold = await ConnectedCalls.party(harness, in: room)?.hold

        // Assert
        let media = ConnectedCalls.media
        #expect(
            Array(harness.engine.operations.dropFirst(before)) == [
                .setHold(media, .hold), .makeOffer(media, .none), .accept(media), .setHold(media, .resume), .makeOffer(media, .none),
                .accept(media),
            ])
        #expect(whileHolding == .local)
        #expect(held == .changed)
        #expect(heldPhase.isConnected)
        #expect(resumed == .changed)
        #expect(resumedHold == HoldState.none)
        let negotiations = harness.sender.submissions.filter { $0.signal.eventType == "m.call.negotiate" }
        #expect(negotiations.map(NegotiationContent.descriptionType) == [.offer, .offer])
    }

    /// Bob's negotiate offer turning his audio send-only holds the call remotely and is answered; his later `sendrecv`
    /// offer clears it.
    @Test func remoteHoldOfferIsAnsweredAndShownAsHeld() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)

        // Act
        await harness.remote(
            "m.call.negotiate", NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "offer", sdp: NegotiationContent.sdp(audio: "sendonly")),
            in: room)
        let held = await ConnectedCalls.party(harness, in: room)?.hold
        let answered = harness.sender.last("m.call.negotiate")
        await harness.remote(
            "m.call.negotiate", NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "offer", sdp: NegotiationContent.sdp(audio: "sendrecv")),
            in: room)
        let resumed = await ConnectedCalls.party(harness, in: room)?.hold

        // Assert
        #expect(held == .remote)
        #expect(NegotiationContent.descriptionType(of: answered) == .answer)
        #expect(resumed == HoldState.none)
    }

    /// An `inactive` audio offer holds as `sendonly` does.
    @Test func inactiveAudioOfferIsARemoteHold() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)

        // Act
        await harness.remote(
            "m.call.negotiate", NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "offer", sdp: NegotiationContent.sdp(audio: "inactive")),
            in: room)

        // Assert
        #expect(await ConnectedCalls.party(harness, in: room)?.hold == .remote)
    }

    /// A new send-only `m.screenshare` video section beside Bob's sending audio is a share, not a hold.
    @Test func newSendOnlyScreenShareSectionIsNotAHold() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        let screen: JSONValue = ["bob-usermedia": ["purpose": "m.usermedia"], "bob-screen": ["purpose": "m.screenshare"]]

        // Act
        await harness.remote(
            "m.call.negotiate",
            NegotiationContent.negotiate(
                "c1", party: "BOBPARTY", type: "offer", sdp: NegotiationContent.sdp(audio: "sendrecv", screen: "sendonly"), metadata: screen),
            in: room)

        // Assert
        #expect(await ConnectedCalls.party(harness, in: room)?.hold == HoldState.none)
    }

    /// A hold whose negotiation gets no answer within the 90 s lifetime it declared rolls back: the tracks come back,
    /// the call stays connected and not held, its waiter learns the failure, and nothing is hung up.
    @Test func holdNegotiationWithoutAnswerRollsBackAndKeepsTheCall() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        let holding = await harness.registry.requestChange(.hold, in: room)
        let before = harness.engine.operations.count

        // Act
        await harness.advance(.seconds(89))
        let stillWaiting = await harness.phase(in: room).negotiationProgress
        await harness.advance(.seconds(1))
        let outcome = await holding.settledOutcome()

        // Assert
        let media = ConnectedCalls.media
        #expect(stillWaiting == .awaitingAnswer)
        #expect(outcome == .failed(.negotiationFailed))
        #expect(Array(harness.engine.operations.dropFirst(before)) == [.rollback(media), .setHold(media, .resume)])
        #expect(await harness.phase(in: room).isConnected)
        #expect(await ConnectedCalls.party(harness, in: room)?.hold == HoldState.none)
        #expect(!harness.sender.types.contains("m.call.hangup"))
    }

    /// A resume that fails leaves the call held: the tracks are replaced by none again.
    @Test func failedResumeLeavesTheCallHeld() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        let holding = await harness.registry.requestChange(.hold, in: room)
        await harness.remote(
            "m.call.negotiate", NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "answer", sdp: NegotiationContent.sdp(audio: "recvonly")),
            in: room)
        _ = await holding.settledOutcome()
        let resuming = await harness.registry.requestChange(.resume, in: room)

        // Act
        await harness.advance(.seconds(90))
        let outcome = await resuming.settledOutcome()

        // Assert
        #expect(outcome == .failed(.negotiationFailed))
        #expect(harness.engine.operations.last == .setHold(ConnectedCalls.media, .hold))
        #expect(await ConnectedCalls.party(harness, in: room)?.hold == .local)
    }

    /// A hold whose offer the engine refuses is undone at once and keeps the call.
    @Test func holdWhoseOfferFailsRestoresTheTracksAtOnce() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        harness.engine.failNext(.negotiationFailed(EngineMessage("refused")))

        // Act
        let outcome = await harness.registry.change(.hold, in: room)

        // Assert
        #expect(outcome == .failed(.negotiationFailed))
        #expect(harness.engine.operations.last == .setHold(ConnectedCalls.media, .resume))
        #expect(await harness.phase(in: room).isConnected)
        #expect(!harness.sender.types.contains("m.call.hangup"))
    }

    /// A microphone muted before the hold is still muted after resuming, and the resume does not touch the mute.
    @Test func muteStateSurvivesHoldAndResume() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        let answer = NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "answer", sdp: NegotiationContent.sdp(audio: "recvonly"))
        await harness.registry.setMute(.microphone, .muted, in: room)

        // Act
        let holding = await harness.registry.requestChange(.hold, in: room)
        await harness.remote("m.call.negotiate", answer, in: room)
        _ = await holding.settledOutcome()
        let resuming = await harness.registry.requestChange(.resume, in: room)
        await harness.remote("m.call.negotiate", answer, in: room)
        _ = await resuming.settledOutcome()

        // Assert
        #expect(await ConnectedCalls.party(harness, in: room)?.mute.microphone == .muted)
        #expect(harness.engine.operations.filter { $0 == .setMute(ConnectedCalls.media, .microphone, .unmuted) }.isEmpty)
    }

    /// The call ending while a hold waits for its answer tells the waiter the call ended.
    @Test func hangingUpDuringAHoldReportsTheCallEnded() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        let holding = await harness.registry.requestChange(.hold, in: room)

        // Act
        await harness.registry.hangUp(in: room)
        let outcome = await holding.settledOutcome()

        // Assert
        #expect(outcome == .failed(.callEnded))
        #expect(await harness.registry.activity() == .quiescent)
    }

    /// The callee's own hold is out when Bob's offer arrives: the polite callee gives the hold up (the tracks come back)
    /// and answers Bob's offer.
    @Test func calleeGivesUpItsHoldInACollision() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        let holding = await harness.registry.requestChange(.hold, in: room)
        let before = harness.engine.operations.count

        // Act
        await harness.remote(
            "m.call.negotiate", NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "offer", sdp: NegotiationContent.sdp(audio: "sendrecv")),
            in: room)
        let outcome = await holding.settledOutcome()

        // Assert
        let media = ConnectedCalls.media
        #expect(outcome == .failed(.negotiationFailed))
        #expect(Array(harness.engine.operations.dropFirst(before)) == [.setHold(media, .resume), .answer(media)])
        #expect(NegotiationContent.descriptionType(of: harness.sender.last("m.call.negotiate")) == .answer)
        #expect(await ConnectedCalls.party(harness, in: room)?.hold == HoldState.none)
    }
}

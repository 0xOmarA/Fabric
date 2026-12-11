import FabricCore
import FabricJSON
import FabricProtocol
import FabricVoIP
import Testing

/// Transitions of ES 1.6.4's table driven through the registry with the fake engine and sender.
@Suite struct CallSessionFlowTests {
    /// The room most tests use.
    private let room = TestIDs.room("flow")

    /// Candidates gathered within 200 ms are embedded in the invite, later ones go out as one batch 2 s after
    /// it, and the rest follow with the end-of-candidates marker when gathering completes.
    @Test func earlyCandidatesAreEmbeddedAndLaterOnesBatchedBeforeTheEndMarker() async throws {
        // Arrange
        let harness = SessionHarness()
        _ = try await harness.registry.startCall(
            in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)
        let media = MediaSessionID(1)

        // Act
        for index in 0..<2 {
            await harness.registry.deliver(.localCandidate(Self.candidate(index)), from: media)
        }
        await harness.advance(.milliseconds(200))
        for index in 2..<5 {
            await harness.registry.deliver(.localCandidate(Self.candidate(index)), from: media)
        }
        await harness.advance(.seconds(2))
        await harness.registry.deliver(.localCandidate(Self.candidate(5)), from: media)
        await harness.registry.deliver(.gatheringComplete, from: media)

        // Assert
        #expect(harness.sender.types == ["m.call.invite", "m.call.candidates", "m.call.candidates"])
        guard case .invite(let offer, let lifetime, _, _) = harness.sender.submissions[0].signal.kind else {
            Issue.record("the first submission is not an invite")
            return
        }
        #expect(lifetime == .seconds(90))
        #expect(offer.revealForEngine().sdp.split(separator: "\r\n").filter { $0.hasPrefix("a=candidate:") }.count == 2)
        #expect(Self.candidateLines(harness.sender.submissions[1]) == ["candidate:2", "candidate:3", "candidate:4"])
        #expect(Self.candidateLines(harness.sender.submissions[2]) == ["candidate:5", ""])
    }

    /// The first answer is selected with `select_answer` naming its party and accepted; a later answer from
    /// another device of the callee changes nothing.
    @Test func firstAnswerIsSelectedAndLaterAnswersIgnored() async throws {
        // Arrange
        let harness = SessionHarness()
        let call = try await harness.registry.startCall(
            in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)
        await harness.advance(.milliseconds(200))
        await harness.remote("m.call.candidates", CallContent.candidates(call.call.rawValue, party: "BOBONE", count: 2), in: room)
        await harness.remote("m.call.candidates", CallContent.candidates(call.call.rawValue, party: "BOBTWO", count: 3), in: room)

        // Act
        await harness.remote("m.call.answer", CallContent.answer(call.call.rawValue, party: "BOBONE"), in: room)
        await harness.remote("m.call.answer", CallContent.answer(call.call.rawValue, party: "BOBTWO"), in: room)
        let phase = await harness.phase(in: room)

        // Assert
        #expect(harness.sender.types == ["m.call.invite", "m.call.select_answer"])
        #expect(harness.sender.submissions[1].signal.kind == .selectAnswer(TestIDs.party("BOBONE")))
        #expect(harness.engine.operations.filter { $0 == .accept(MediaSessionID(1)) }.count == 1)
        #expect(harness.engine.operations.last == .addRemote(MediaSessionID(1), 2))
        guard case .connecting(let party, _) = phase else {
            Issue.record("expected connecting, got \(String(describing: phase))")
            return
        }
        #expect(party.remote == CallParty(user: SessionHarness.bob, party: TestIDs.party("BOBONE")))
        #expect(party.role == .caller)
    }

    /// An answered incoming call whose caller selects another device's answer ends as `answeredElsewhere`
    /// without sending anything, and its media is released.
    @Test func selectAnswerNamingAnotherPartyEndsTheCalleeWithoutSending() async throws {
        // Arrange
        let harness = SessionHarness()
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)
        await harness.registry.answer(in: room, capture: SessionHarness.capture)
        await harness.advance(.milliseconds(200))
        let sentBefore = harness.sender.types

        // Act
        await harness.remote("m.call.select_answer", CallContent.selectAnswer("c1", party: "BOBPARTY", selected: "ELSEWHERE"), in: room)
        let outcome = await harness.registry.outcome(of: CallKey(room: room, call: TestIDs.call("c1")))

        // Assert
        #expect(sentBefore == ["m.call.answer"])
        #expect(harness.sender.types == ["m.call.answer"])
        #expect(outcome == .answeredElsewhere)
        #expect(harness.engine.live.isEmpty)
        #expect(await harness.registry.activity() == .quiescent)
    }

    /// An invite in another room during a call is presented as call waiting; answering it hangs up the active
    /// call first, so only one call is ever in progress (V6).
    @Test func waitingCallInAnotherRoomIsPresentedAndAnsweringItHangsUpTheActiveOne() async throws {
        // Arrange
        let harness = SessionHarness()
        let other = TestIDs.room("other")
        let active = try await harness.registry.startCall(
            in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)
        await harness.advance(.milliseconds(200))
        await harness.remote("m.call.invite", CallContent.invite("waiting", party: "CAROLPTY"), from: TestIDs.user("@carol:fabric.test"), in: other)
        let waiting = await harness.registry.sessions().map(\.phase.activity)

        // Act
        await harness.registry.answer(in: other, capture: SessionHarness.capture)
        let sessions = await harness.registry.sessions()
        let outcome = await harness.registry.outcome(of: active)

        // Assert
        #expect(waiting == [.active, .waiting] || waiting == [.waiting, .active])
        #expect(outcome == .localHangup)
        #expect(sessions.map(\.call.room) == [other])
        #expect(harness.sender.types == ["m.call.invite", "m.call.hangup"])
        #expect(harness.engine.live == [MediaSessionID(2)])
    }

    @Test func waitingAnswerClaimsTheActiveSlotDuringOldMediaTeardown() async throws {
        let harness = SessionHarness()
        let registry = harness.registry
        let waiting = TestIDs.room("waiting")
        let other = TestIDs.room("new outgoing")
        _ = try await registry.startCall(in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)
        await harness.remote("m.call.invite", CallContent.invite("waiting", party: "BOBPARTY"), in: waiting)
        harness.engine.holdNext(.end)
        async let answering: Void = registry.answer(in: waiting, capture: SessionHarness.capture)
        await harness.engine.parked()
        await #expect(throws: CallStartRefusal.anotherCallActive) {
            try await registry.startCall(in: other, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)
        }
        #expect(harness.engine.live == [MediaSessionID(1)])
        harness.engine.releaseParked()
        await answering

        #expect(await registry.sessions().map(\.call.room) == [waiting])
        #expect(harness.engine.live == [MediaSessionID(2)])
        await registry.hangUp(in: waiting)
        await registry.hangUp(in: other)
    }

    @Test func redialWaitsForThePreviousAudioSessionToClose() async throws {
        let harness = SessionHarness()
        let registry = harness.registry
        _ = try await registry.startCall(in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)
        harness.engine.holdNext(.end)
        async let hangingUp: Void = registry.hangUp(in: room)
        await harness.engine.parked()
        let redial: Result<CallKey, CallStartRefusal>
        do {
            redial = .success(try await registry.startCall(
                in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture))
        } catch {
            redial = .failure(error)
        }
        #expect(harness.engine.live == [MediaSessionID(1)])
        harness.engine.releaseParked()
        await hangingUp
        _ = try redial.get()

        #expect(harness.engine.live == [MediaSessionID(2)])
        await registry.hangUp(in: room)
    }

    /// While `run()` runs, the registry follows the engine's event stream: a connection reported there moves
    /// the call to `connected`, observed through `updates()`.
    @Test func engineEventStreamDrivesTheSessionWhileRunning() async throws {
        let harness = SessionHarness()
        let registry = harness.registry
        await withDiscardingTaskGroup { group in
            // Arrange
            group.addTask { await registry.run() }
            await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)
            await registry.answer(in: room, capture: SessionHarness.capture)
            await harness.advance(.milliseconds(200))
            var updates = await registry.updates().makeAsyncIterator()

            // Act
            harness.engine.emit(.connection(.connected), on: MediaSessionID(1))
            let update = await updates.next()
            group.cancelAll()

            // Assert
            #expect(update?.phase.isConnectedPhase == true)
            #expect(await harness.phase(in: room).isConnected)
        }
    }

    /// Without an ICE connection the call hangs up with `ice_failed` after 30 s in `connecting`: no media connection
    /// was established (spec `m.call.hangup`).
    @Test func connectingWithoutIceHangsUpAfterThirtySeconds() async throws {
        // Arrange
        let harness = SessionHarness()
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)
        await harness.registry.answer(in: room, capture: SessionHarness.capture)
        await harness.advance(.milliseconds(200))

        // Act
        await harness.advance(.milliseconds(29_900))
        let before = await harness.phase(in: room)
        await harness.advance(.milliseconds(100))
        let outcome = await harness.registry.outcome(of: CallKey(room: room, call: TestIDs.call("c1")))

        // Assert
        #expect(before.isConnecting)
        #expect(outcome == .iceFailed)
        #expect(harness.sender.last("m.call.hangup").signal.kind == .hangup(.iceFailed))
        #expect(harness.engine.live.isEmpty)
    }

    /// A disconnection of 5 s restarts ICE through `m.call.negotiate`; the call is still restarting 25 s after the loss,
    /// and when no connection returned within 30 s of it the call hangs up with `ice_timeout`, since media had been
    /// exchanged (spec `m.call.hangup`).
    @Test func disconnectionRestartsIceAndFailsThirtySecondsAfterTheLoss() async throws {
        // Arrange
        let harness = SessionHarness()
        let media = MediaSessionID(1)
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)
        await harness.registry.answer(in: room, capture: SessionHarness.capture)
        await harness.advance(.milliseconds(200))
        await harness.registry.deliver(.connection(.connected), from: media)
        await harness.registry.deliver(.connection(.disconnected), from: media)

        // Act
        await harness.advance(.seconds(5))
        let restarted = await harness.phase(in: room)
        await harness.advance(.seconds(20))
        let stillRestarting = await harness.phase(in: room)
        await harness.advance(.seconds(5))
        let outcome = await harness.registry.outcome(of: CallKey(room: room, call: TestIDs.call("c1")))

        // Assert
        guard case .renegotiating(_, let negotiation) = restarted else {
            Issue.record("expected renegotiating, got \(String(describing: restarted))")
            return
        }
        #expect(negotiation.progress == .awaitingAnswer)
        #expect(stillRestarting == restarted)
        #expect(harness.engine.operations.contains(.makeOffer(media, .restart)))
        #expect(harness.sender.types.filter { $0 == "m.call.negotiate" }.count == 1)
        #expect(outcome == .iceTimeout)
        #expect(harness.sender.last("m.call.hangup").signal.kind == .hangup(.iceTimeout))
    }

    /// Declining a version 0 invite sends a hangup, since version 0 has no reject; a version 1 invite gets
    /// `m.call.reject`.
    @Test func declineSendsRejectFromVersionOneAndHangupToVersionZero() async throws {
        // Arrange
        let harness = SessionHarness()
        let legacyRoom = TestIDs.room("legacy")
        await harness.remote("m.call.invite", CallContent.invite("current", party: "BOBPARTY"), in: room)
        await harness.remote("m.call.invite", CallContent.invite("legacy", party: nil, version: 0), in: legacyRoom)

        // Act
        await harness.registry.decline(in: room)
        await harness.registry.decline(in: legacyRoom)

        // Assert
        #expect(harness.sender.types == ["m.call.reject", "m.call.hangup"])
        #expect(harness.sender.submissions[1].signal.kind == .hangup(.userHangup))
        #expect(await harness.registry.outcome(of: CallKey(room: room, call: TestIDs.call("current"))) == .declined)
        #expect(harness.engine.requests.isEmpty)
    }

    /// An invite with less ring time left than the system ring's 10 s minimum is not presented (an age of 61 s is
    /// clamped to 10 s, leaving 50 s of a 60 s lifetime, so only a lifetime of 19 s or less is refused), and a
    /// re-delivered invite of a declined call does not ring again.
    @Test func expiredAndAlreadyFinishedInvitesAreNotPresented() async throws {
        // Arrange
        let harness = SessionHarness()
        let stale = TestIDs.room("stale")
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)
        await harness.registry.decline(in: room)

        // Act
        await harness.remote("m.call.invite", CallContent.invite("c1", party: "BOBPARTY"), in: room)
        await harness.remote(
            "m.call.invite", CallContent.invite("old", party: "BOBPARTY", lifetime: 19_000), in: stale,
            age: EventAge.atReceipt(reportedMilliseconds: 61_000, window: .unobserved))
        let sessions = await harness.registry.sessions()

        // Assert
        #expect(sessions.isEmpty)
        #expect(harness.sender.types == ["m.call.reject"])
    }

    /// One local host candidate for media section 0.
    private static func candidate(_ index: Int) -> SignallingPayload<IceCandidate> {
        SignallingPayload(IceCandidate(candidate: "candidate:\(index) 1 udp 1 192.0.2.1 5000 typ host", sdpMid: "0", sdpMLineIndex: 0))
    }

    /// The candidate lines of a candidates submission, cut at the first space.
    private static func candidateLines(_ submission: Submission) -> [String] {
        guard case .candidates(let list) = submission.signal.kind else {
            return []
        }
        return list.revealForEngine().map { $0.candidate.split(separator: " ").first.map(String.init) ?? "" }
    }
}

extension CallSessionPhase {
    /// Whether the phase is `connected`.
    var isConnectedPhase: Bool {
        guard case .connected = self else { return false }
        return true
    }
}

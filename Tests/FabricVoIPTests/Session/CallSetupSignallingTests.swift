import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricTestTime
import FabricVoIP
import Testing

/// ES-B17's gating half (owner decision 18): call setup waits on no timer and asks for no TURN credentials on its
/// critical path. The wall-clock p95 of a real setup against the aiortc peer is a report (`CallSetupReportTests`).
@Suite struct CallSetupSignallingTests {
    /// The room of the call.
    private let room = TestIDs.room("setup")

    /// An outgoing video call whose host candidates are gathered at once goes from `startCall` to connected with the
    /// clock never moving: the invite leaves as soon as gathering completes (its candidates embedded, no batch
    /// window), the answer is selected and the session is connected when the engine reports the connection, with
    /// no deadline left armed. The account's server has no TURN (a 404 cached when the call was offered), so setup
    /// sends no `/voip/turnServer` request and prepares the media with no ICE server: host candidates only. After
    /// the hang-up the registry holds nothing and the engine no session.
    @Test func callSetupSignallingHasNoTimerAndNoTurnRequest() async throws {
        // Arrange
        let clock = ManualClock()
        let turn = ScriptedTurnServer(answers: [.failure(.rejected(.notFound, status: 404))])
        let cache = TurnCredentialCache(sender: turn, account: TurnFixture.account, time: TurnFixture.time(clock))
        await cache.ringArrived()
        let engine = FakeEngine()
        let sender = FakeSender()
        let registry = CallSessionRegistry(
            ownUser: SessionHarness.alice, engine: engine, sender: sender, iceServers: cache, time: TurnFixture.time(clock))
        let media = MediaSessionID(1)

        // Act
        let call = try await registry.startCall(
            in: room, target: .user(SessionHarness.bob), media: .video, capture: SessionHarness.capture)
        for index in 0..<2 {
            await registry.deliver(.localCandidate(Self.hostCandidate(index)), from: media)
        }
        await registry.deliver(.gatheringComplete, from: media)
        let sentBeforeAnswer = sender.types
        let invite = try #require(sender.submissions.first, "no invite left before the clock moved")
        await invite.reporter.report(.transmitAttempted)
        await invite.reporter.report(.delivered(try EventId("$invite:fabric.test")))
        await registry.receive(
            Signals.decode("m.call.answer", CallContent.answer(call.call.rawValue, party: "BOBONE"), from: SessionHarness.bob), in: room,
            age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await registry.deliver(.connection(.connected), from: media)
        let connected = await registry.sessions().first?.phase
        let whileConnected = await registry.activity()
        await registry.hangUp(in: room)
        let afterHangUp = await registry.activity()

        // Assert
        #expect(clock.now == ManualClock.Instant(offset: .zero))
        #expect(turn.requests == 1)
        #expect(engine.requests[media]?.iceServers == [])
        #expect(sentBeforeAnswer == ["m.call.invite", "m.call.candidates"])
        #expect(Self.embeddedCandidates(of: invite) == 2)
        #expect(sender.types == ["m.call.invite", "m.call.candidates", "m.call.select_answer", "m.call.hangup"])
        #expect(connected.isConnected)
        #expect(whileConnected.wake == .idle)
        #expect(afterHangUp == .quiescent)
        #expect(engine.live.isEmpty)
    }

    /// A host candidate of loopback.
    private static func hostCandidate(_ index: Int) -> SignallingPayload<IceCandidate> {
        SignallingPayload(IceCandidate(candidate: "candidate:\(index) 1 udp 1 127.0.0.1 \(5_000 + index) typ host", sdpMid: "0", sdpMLineIndex: 0))
    }

    /// The candidate lines embedded in an invite's offer.
    private static func embeddedCandidates(of submission: Submission) -> Int {
        guard case .invite(let offer, _, _, _) = submission.signal.kind else {
            return 0
        }
        return offer.revealForEngine().sdp.split(separator: "\r\n").filter { $0.hasPrefix("a=candidate:") }.count
    }
}

import FabricCore
import FabricJSON
import FabricProtocol
import FabricVoIP
import Testing

/// V4 of ES 1.6: a call is never tied to the interface, and every phase reaches `ended` with everything
/// released, whatever order user actions, remote events, engine events, failures and time arrive in.
@Suite struct RandomCallSequenceTests {
    /// The number of random sequences.
    static let sequenceCount = 1_000
    /// The shards the sequences run in, each a case of its own of 100 sequences.
    static let sequenceShards = 10
    /// The seed of sequence `index`.
    static func seed(_ index: Int) -> UInt64 {
        UInt64(index) &* 0x2545_F491_4F6C_DD1D &+ 7
    }

    /// 1,000 random sequences of up to 60 steps over two rooms with the fake engine, holds, resumes, upgrades, shares,
    /// hold and video offers and selected rejects among them, a hundred per case: after every step the engine's live
    /// media sessions are exactly those the live sessions hold and at most one session is active; after hanging up
    /// whatever is left and collecting every change's outcome, the registry holds nothing, every media session the
    /// engine prepared was ended and its event stream finished.
    @Test(arguments: 0..<RandomCallSequenceTests.sequenceShards) func randomCallEventSequencesAlwaysEndWithEverythingReleased(shard: Int) async throws {
        // Arrange
        let length = Self.sequenceCount / Self.sequenceShards
        let seeds = (shard * length..<(shard + 1) * length).map(Self.seed)
        var violations: [SequenceViolation] = []

        // Act
        for seed in seeds {
            let outcome = await RandomCallRun(seed: seed).play(steps: 60)
            violations += outcome.violations
        }

        // Assert
        #expect(seeds.count == length)
        #expect(violations.isEmpty, "first violations: \(violations.prefix(3))")
    }

    /// The random sequences reach every phase a call passes through, so the invariants above are checked in each:
    /// sequences 0, 1, 2, 8 and 353 of the thousand (the first to reach a phase not reached before) between them
    /// prepare an invite, invite, ring, answer, connect, become connected and renegotiate.
    @Test func randomCallEventSequencesReachEveryPhase() async throws {
        // Arrange
        let seeds = [0, 1, 2, 8, 353].map(Self.seed)
        var reachedPhases: Set<String> = []

        // Act
        for seed in seeds {
            reachedPhases.formUnion(await RandomCallRun(seed: seed).play(steps: 60).phases)
        }

        // Assert
        #expect(reachedPhases.isSuperset(of: ["preparingInvite", "inviting", "incoming", "answering", "connecting", "connected", "renegotiating"]))
    }
}

/// One random sequence against a fresh registry.
private final class RandomCallRun {
    /// The rooms calls happen in.
    static let rooms = [TestIDs.room("one"), TestIDs.room("two")]
    /// Call IDs peers use: lesser and greater than any generated one, and ordinary ones.
    static let peerCalls = ["0", "~", "m1", "m2"]
    /// Remote parties.
    static let parties = ["BOBONE", "BOBTWO"]

    /// The registry and its fakes.
    let harness = SessionHarness()
    /// The seed, reported with violations.
    let seed: UInt64
    /// The changes the run asked for, collected once everything is hung up.
    private var requests: [ChangeRequest] = []

    /// A run for `seed`.
    init(seed: UInt64) {
        self.seed = seed
    }

    /// Plays `steps` random steps, checking the invariants after each, then hangs up everything and checks
    /// that nothing is held.
    func play(steps: Int) async -> RunOutcome {
        var generator = SeededGenerator(seed: seed)
        var violations: [SequenceViolation] = []
        var phases: Set<String> = []
        for step in 0..<steps {
            if Int.random(in: 0..<10, using: &generator) == 0 {
                await stepWhilePreparing(using: &generator)
            } else {
                await self.step(using: &generator)
            }
            let sessions = await harness.registry.sessions()
            phases.formUnion(sessions.map { Self.name(of: $0.phase) })
            violations += await invariants(sessions, step: step)
        }
        for session in await harness.registry.sessions() {
            await harness.registry.hangUp(in: session.call.room)
        }
        await harness.advance(.seconds(3_600))
        for request in requests {
            _ = await request.outcome()
        }
        let activity = await harness.registry.activity()
        let prepared = Set(harness.engine.requests.keys)
        if activity != .quiescent || !harness.engine.live.isEmpty || harness.engine.finishedStreams != prepared {
            violations.append(SequenceViolation(seed: seed, step: steps, detail: "not released: \(activity), live \(harness.engine.live)"))
        }
        return RunOutcome(violations: violations, phases: phases)
    }

    /// The invariants after one step.
    private func invariants(_ sessions: [CallSessionSnapshot], step: Int) async -> [SequenceViolation] {
        let held = Set(sessions.compactMap(\.phase.mediaSession))
        let active = sessions.filter { $0.phase.activity == .active }.count
        let ended = sessions.filter { $0.phase.activity == .finished }.count
        var found: [SequenceViolation] = []
        if harness.engine.live != held {
            found.append(SequenceViolation(seed: seed, step: step, detail: "engine \(harness.engine.live) vs held \(held)"))
        }
        if active > 1 || ended > 0 {
            found.append(SequenceViolation(seed: seed, step: step, detail: "\(active) active, \(ended) ended among live"))
        }
        return found
    }

    /// Starts or answers a call whose `prepare` stays in flight while another random step runs, then lets it
    /// finish: a media session created after its call ended must still be released.
    private func stepWhilePreparing(using generator: inout SeededGenerator) async {
        let room = Self.rooms.randomElement(using: &generator) ?? Self.rooms[0]
        let registry = harness.registry
        let sessions = await registry.sessions()
        let answering = sessions.contains { $0.call.room == room && $0.phase.activity == .waiting }
        let starting = !sessions.contains { $0.call.room == room || $0.phase.activity == .active }
        guard answering || starting else {
            await step(using: &generator)
            return
        }
        harness.engine.holdNextPrepare()
        let action = Task {
            if answering {
                await registry.answer(in: room, capture: SessionHarness.capture)
            } else {
                _ = try? await registry.startCall(
                    in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)
            }
        }
        await harness.engine.parked()
        await step(using: &generator)
        harness.engine.releaseParked()
        await action.value
    }

    /// One random step.
    private func step(using generator: inout SeededGenerator) async {
        let room = Self.rooms.randomElement(using: &generator) ?? Self.rooms[0]
        let session = await harness.registry.sessions().first { $0.call.room == room }
        let call = Bool.random(using: &generator)
            ? session?.call.call.rawValue ?? "m1" : Self.peerCalls.randomElement(using: &generator) ?? "m1"
        let party = Self.parties.randomElement(using: &generator) ?? "BOBONE"
        switch Int.random(in: 0..<26, using: &generator) {
        case 0:
            _ = try? await harness.registry.startCall(
                in: room, target: .user(SessionHarness.bob), media: .voice, capture: SessionHarness.capture)
        case 1:
            await harness.remote("m.call.invite", CallContent.invite(Self.peerCalls.randomElement(using: &generator) ?? "m1", party: party), in: room)
        case 2:
            await harness.registry.answer(in: room, capture: SessionHarness.capture)
        case 3:
            await harness.registry.decline(in: room)
        case 4:
            await harness.registry.hangUp(in: room)
        case 5:
            await harness.registry.setMute(.microphone, Bool.random(using: &generator) ? .muted : .unmuted, in: room)
        case 6:
            await harness.remote("m.call.answer", CallContent.answer(call, party: party), in: room)
        case 7:
            await harness.remote("m.call.select_answer", CallContent.selectAnswer(call, party: party, selected: Self.parties.randomElement(using: &generator) ?? party), in: room)
        case 8:
            await harness.remote(Bool.random(using: &generator) ? "m.call.reject" : "m.call.hangup", Bool.random(using: &generator) ? CallContent.reject(call, party: party) : CallContent.hangup(call, party: party), in: room)
        case 9:
            await harness.remote("m.call.candidates", CallContent.candidates(call, party: party, count: 2), in: room)
        case 10:
            await harness.remote("m.call.negotiate", Self.negotiate(call, party: party, offer: Bool.random(using: &generator)), in: room)
        case 11, 12:
            await mediaEvent(using: &generator)
        case 13, 14:
            await signalProgress(using: &generator)
        case 15, 16:
            let durations: [Duration] = [.milliseconds(50), .milliseconds(250), .seconds(2), .seconds(6), .seconds(11), .seconds(20), .seconds(40), .seconds(100)]
            await harness.advance(durations.randomElement(using: &generator) ?? .seconds(1))
        case 17:
            await harness.registry.networkChanged()
        case 18:
            await harness.registry.memberLeft(SessionHarness.bob, in: room)
        case 20, 21:
            let changes: [CallMediaChange] = [
                .hold, .resume, .turnOnCamera(.synthetic(.frameCounter)), .startSharing(ScreenShareSelection(contentID: "screen")), .stopSharing,
            ]
            requests.append(await harness.registry.requestChange(changes.randomElement(using: &generator) ?? .hold, in: room))
        case 22:
            let directions = ["sendrecv", "sendonly", "inactive", "recvonly"]
            let sdp = NegotiationContent.sdp(
                audio: directions.randomElement(using: &generator) ?? "sendrecv", video: Bool.random(using: &generator) ? "sendrecv" : nil,
                screen: Bool.random(using: &generator) ? "sendonly" : nil)
            let type = Bool.random(using: &generator) ? "offer" : "answer"
            await harness.remote(
                "m.call.negotiate",
                NegotiationContent.negotiate(call, party: party, type: type, sdp: sdp, metadata: NegotiationContent.bobsStreams), in: room)
        case 23:
            await harness.remote("m.call.reject", CallContent.reject(call, party: party), in: room)
            await harness.remote("m.call.select_answer", CallContent.selectAnswer(call, party: "CALLER", selected: party), in: room)
        case 24:
            await harness.remote("m.call.reject", CallContent.reject(call, party: "OWNTWO"), from: SessionHarness.alice, in: room)
            await harness.remote("m.call.select_answer", CallContent.selectAnswer(call, party: party, selected: "OWNTWO"), in: room)
        case 25:
            await harness.registry.deliver(.screenShareStopped, from: ConnectedCalls.media)
        default:
            let failures: [CallMediaFailure] = [.negotiationFailed(EngineMessage("rejected")), .deviceUnavailable(.microphone), .iceConfigurationRejected]
            harness.engine.failNext(failures.randomElement(using: &generator) ?? .iceConfigurationRejected)
        }
    }

    /// Delivers a random engine event for a random media session, live or not.
    private func mediaEvent(using generator: inout SeededGenerator) async {
        let prepared = harness.engine.requests.keys.sorted { $0.value < $1.value }
        guard let session = prepared.randomElement(using: &generator) else {
            return
        }
        let events: [CallMediaEvent] = [
            .localCandidate(SignallingPayload(IceCandidate(candidate: "candidate:1 1 udp 1 192.0.2.1 5000 typ host", sdpMid: "0", sdpMLineIndex: 0))),
            .gatheringComplete, .connection(.connected), .connection(.connected), .connection(.disconnected), .connection(.failed),
            .connection(.checking), .remoteStreams(RemoteStreams(audio: 1, video: 0)), .stats(.good),
            .captureFailed(.deviceUnavailable(.microphone)),
        ]
        await harness.registry.deliver(events.randomElement(using: &generator) ?? .gatheringComplete, from: session)
    }

    /// Reports random progress for a random submission.
    private func signalProgress(using generator: inout SeededGenerator) async {
        guard let submission = harness.sender.submissions.randomElement(using: &generator) else {
            return
        }
        let progress: [CallSignalProgress] = [.transmitAttempted, .transmitAttempted, .delivered(TestIDs.event("sent")), .delivered(TestIDs.event("sent")), .failed(.refused)]
        await submission.reporter.report(progress.randomElement(using: &generator) ?? .transmitAttempted)
    }

    /// An `m.call.negotiate` carrying an offer or an answer.
    private static func negotiate(_ call: String, party: String, offer: Bool) -> JSONValue {
        [
            "call_id": .string(call), "version": "1", "party_id": .string(party), "lifetime": 10_000,
            "description": ["type": offer ? "offer" : "answer", "sdp": .string(CallContent.sdp(video: false))],
        ]
    }

    /// A phase's case name.
    private static func name(of phase: CallSessionPhase) -> String {
        switch phase {
        case .preparingInvite: "preparingInvite"
        case .inviting: "inviting"
        case .incoming: "incoming"
        case .answering: "answering"
        case .connecting: "connecting"
        case .connected: "connected"
        case .renegotiating: "renegotiating"
        case .ended: "ended"
        }
    }
}

/// What one run found.
private struct RunOutcome {
    /// Invariant violations.
    let violations: [SequenceViolation]
    /// The phases the run's sessions passed through.
    let phases: Set<String>
}

/// One invariant violation, with what reproduces it.
struct SequenceViolation: Sendable, CustomStringConvertible {
    /// The run's seed.
    let seed: UInt64
    /// The step after which it was found.
    let step: Int
    /// What was wrong.
    let detail: String

    /// `seed <n> step <k>: <detail>`.
    var description: String { "seed \(seed) step \(step): \(detail)" }
}

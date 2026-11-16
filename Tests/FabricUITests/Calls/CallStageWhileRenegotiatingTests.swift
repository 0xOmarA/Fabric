import FabricCore
import FabricProtocol
import FabricTestTime
import FabricUI
import FabricVoIP
import Testing

/// What the call window says while a connected call renegotiates (ES 1.6.7, CR-W14-17 (2)), built by `CallFacts` from
/// the real session registry's snapshot: a hold, resume, camera or share being negotiated leaves the connection as it
/// is, so the call reads as connected; only an ICE restart interrupts the connection and reads as reconnecting.
@MainActor
@Suite struct CallStageWhileRenegotiatingTests {
    /// The room of every case.
    nonisolated private static let room = CallIDs.room("renegotiating")

    /// Hold Call in a connected call: while the hold's negotiate offer waits for Bob's answer, the registry's session
    /// is renegotiating for the hold and the window's facts read connected, not reconnecting.
    @Test func callBeingHeldStaysConnectedWhileItsNegotiationRuns() async throws {
        // Arrange
        let rig = try await RenegotiatingCall.connected(in: Self.room)

        // Act
        let request = await rig.registry.requestChange(.hold, in: Self.room)
        let snapshot = await rig.registry.sessions().first { $0.call.room == Self.room }
        let facts = snapshot.map { CallFacts($0, after: nil) }
        await rig.registry.hangUp(in: Self.room)
        _ = await request.outcome()

        // Assert
        #expect(rig.inviteDelivered)
        #expect(snapshot.flatMap { RenegotiatingCall.purpose(of: $0) } == .hold)
        #expect(facts?.stage == .connected(nil))
    }

    /// ICE reports the connection lost: before any restart, during the 5 s grace, the window reads reconnecting, not
    /// connected; a hold negotiated over that lost connection reads reconnecting too.
    @Test func lostConnectionReadsAsReconnectingBeforeAnyRestart() async throws {
        // Arrange
        let rig = try await RenegotiatingCall.connected(in: Self.room)

        // Act
        await rig.registry.deliver(.connection(.disconnected), from: MediaSessionID(1))
        let lost = await rig.registry.sessions().first { $0.call.room == Self.room }.map { CallFacts($0, after: nil) }
        let request = await rig.registry.requestChange(.hold, in: Self.room)
        let holding = await rig.registry.sessions().first { $0.call.room == Self.room }.map { CallFacts($0, after: nil) }
        await rig.registry.hangUp(in: Self.room)
        _ = await request.outcome()

        // Assert
        #expect(lost?.stage == .reconnecting(nil))
        #expect(holding?.stage == .reconnecting(nil))
    }

    /// A network change in a connected call restarts ICE: while the restart's offer waits for Bob's answer, the
    /// registry's session is renegotiating for the restart and the window's facts read reconnecting.
    @Test func iceRestartReadsAsReconnectingWhileItsNegotiationRuns() async throws {
        // Arrange
        let rig = try await RenegotiatingCall.connected(in: Self.room)

        // Act
        await rig.registry.networkChanged()
        let snapshot = await rig.registry.sessions().first { $0.call.room == Self.room }
        let facts = snapshot.map { CallFacts($0, after: nil) }
        await rig.registry.hangUp(in: Self.room)

        // Assert
        #expect(rig.inviteDelivered)
        #expect(snapshot.flatMap { RenegotiatingCall.purpose(of: $0) } == .iceRestart)
        #expect(facts?.stage == .reconnecting(nil))
    }
}

/// A voice call the account placed to Bob over the real registry, a scripted engine and a manual clock, brought to
/// connected: the invite is delivered, Bob's version 1 answer describing his `m.usermedia` stream arrives and ICE
/// connects.
private struct RenegotiatingCall {
    /// The registry holding the call.
    let registry: CallSessionRegistry
    /// Whether the invite reached the signalling path and was reported delivered before Bob answered.
    let inviteDelivered: Bool

    /// The connected call in `room`.
    static func connected(in room: RoomId) async throws -> RenegotiatingCall {
        let time = ManualTimeSource()
        let sender = DeliveringSender()
        let registry = CallSessionRegistry(
            ownUser: CallIDs.user("me"), engine: ScriptedEngine(), sender: sender, iceServers: NoIceServers(),
            time: time.timeSource)
        let call = try await registry.startCall(
            in: room, target: .user(CallIDs.user("bob")), media: .voice, capture: CapturePlan(audio: .receiveOnly, video: .none))
        await time.advance(by: .milliseconds(200))
        await registry.fireDueTimers()
        let delivered = await sender.deliverLast("m.call.invite", as: try EventId("$invite"))
        try await registry.receive(
            answer(to: call.call), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await registry.deliver(.connection(.connected), from: MediaSessionID(1))
        return RenegotiatingCall(registry: registry, inviteDelivered: delivered)
    }

    /// What the snapshot's session renegotiates for; nothing when it is not renegotiating.
    static func purpose(of snapshot: CallSessionSnapshot) -> NegotiationPurpose? {
        guard case .renegotiating(_, let negotiation) = snapshot.phase else {
            return nil
        }
        return negotiation.purpose
    }

    /// Bob's version 1 answer to `call`, sending audio in his one `m.usermedia` stream.
    private static func answer(to call: CallID) throws -> CallSignal {
        let sdp = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:0\r\na=sendrecv\r\n"
        let streams = RemoteStreamDescription.described([
            DescribedStream(id: MediaStreamID("bob-usermedia"), purpose: .userMedia, audio: .unmuted, video: .unmuted)
        ])
        return CallSignal(
            call: call, sender: CallParty(user: CallIDs.user("bob"), party: try CallPartyID("BOBPARTY")), level: .current,
            kind: .answer(AnswerSignal(answer: SignallingPayload(SessionDescription(type: .answer, sdp: sdp)), streams: streams)))
    }
}

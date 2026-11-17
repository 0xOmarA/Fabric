import FabricCore
import FabricProtocol
import FabricTestTime
import FabricUI
import FabricVoIP

/// A call the account placed to Bob over the real session registry, the scripted engine and a manual clock, which a
/// test brings as far as it needs: the invite out, Bob's version 1 answer describing his streams, ICE connected, and
/// Bob's answers to the account's renegotiations. The window's facts and the registry actions are then read from what
/// the registry really does.
struct RegistryCall {
    /// The registry holding the call.
    let registry: CallSessionRegistry
    /// The engine, which records what the call asks of it.
    let engine: ScriptedEngine
    /// The room of the call.
    let room: RoomId
    /// The call.
    let call: CallKey
    /// The registry's clock, which a test moves to expire a negotiation.
    let time: ManualTimeSource

    /// Bob's party.
    nonisolated static let bob = CallParty(user: CallIDs.user("bob"), party: try? CallPartyID("BOBPARTY"))

    /// A call of `media` capturing `capture`, placed to Bob in `room` and with its invite delivered.
    static func placed(
        in room: RoomId, media: FabricVoIP.CallMedia = .voice, capture: CapturePlan = CapturePlan(audio: .receiveOnly, video: .none)
    ) async throws -> RegistryCall {
        let time = ManualTimeSource()
        let sender = DeliveringSender()
        let engine = ScriptedEngine()
        let registry = CallSessionRegistry(
            ownUser: CallIDs.user("me"), engine: engine, sender: sender, iceServers: NoIceServers(), time: time.timeSource)
        let call = try await registry.startCall(in: room, target: .user(CallIDs.user("bob")), media: media, capture: capture)
        await time.advance(by: .milliseconds(200))
        await registry.fireDueTimers()
        _ = await sender.deliverLast("m.call.invite", as: try EventId("$invite"))
        return RegistryCall(registry: registry, engine: engine, room: room, call: call, time: time)
    }

    /// A voice call placed to Bob, answered by him and connected.
    static func connected(in room: RoomId) async throws -> RegistryCall {
        let call = try await placed(in: room)
        try await call.answer()
        return call
    }

    /// Bob answers with version 1, describing his one `m.usermedia` stream, and ICE connects.
    func answer() async throws {
        let streams = RemoteStreamDescription.described([
            DescribedStream(id: MediaStreamID("bob-usermedia"), purpose: .userMedia, audio: .unmuted, video: .unmuted)
        ])
        let signal = CallSignal(
            call: call.call, sender: Self.bob, level: .current,
            kind: .answer(AnswerSignal(answer: SignallingPayload(SessionDescription(type: .answer, sdp: Self.sdp)), streams: streams)))
        await registry.receive(signal, in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        await registry.deliver(.connection(.connected), from: MediaSessionID(1))
    }

    /// Bob answers the account's renegotiation offer, still describing his one stream.
    func answerNegotiation() async {
        let streams = RemoteStreamDescription.described([
            DescribedStream(id: MediaStreamID("bob-usermedia"), purpose: .userMedia, audio: .unmuted, video: .unmuted)
        ])
        let signal = CallSignal(
            call: call.call, sender: Self.bob, level: .current,
            kind: .negotiate(
                NegotiateSignal(description: SignallingPayload(SessionDescription(type: .answer, sdp: Self.sdp)), lifetime: .seconds(90), streams: streams)))
        await registry.receive(signal, in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
    }

    /// The call's session now.
    func snapshot() async -> CallSessionSnapshot? {
        await registry.sessions().first { $0.call.room == room }
    }

    /// Starts `press` and returns the first snapshot of the call that `matches`, or `nil` when the press returned before
    /// one came, with the press's task, which the test ends (a press that waits for Bob's answer returns once the call
    /// ends). Each snapshot is the registry's own update, read as it is published, so nothing waits on a clock.
    func observe(
        _ press: @escaping @Sendable () async -> Void, until matches: @escaping @Sendable (CallSessionSnapshot) -> Bool
    ) async -> (CallSessionSnapshot?, Task<Void, Never>) {
        let updates = await registry.updates()
        let (events, sink) = AsyncStream<PressEvent>.makeStream()
        let forwarding = Task {
            for await snapshot in updates {
                sink.yield(.snapshot(snapshot))
            }
        }
        let pressing = Task {
            await press()
            sink.yield(.returned)
        }
        var found: CallSessionSnapshot?
        loop: for await event in events {
            switch event {
            case .snapshot(let snapshot) where matches(snapshot):
                found = snapshot
                break loop
            case .snapshot:
                continue
            case .returned:
                break loop
            }
        }
        forwarding.cancel()
        return (found, pressing)
    }

    /// One audio section, sending both ways.
    nonisolated static let sdp = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:0\r\na=sendrecv\r\n"

    /// What a session renegotiates for; nothing when it is not renegotiating.
    static func purpose(of snapshot: CallSessionSnapshot) -> NegotiationPurpose? {
        guard case .renegotiating(_, let negotiation) = snapshot.phase else {
            return nil
        }
        return negotiation.purpose
    }
}

/// What the observer of a press saw next.
private enum PressEvent: Sendable {
    /// The registry published a snapshot.
    case snapshot(CallSessionSnapshot)
    /// The press returned.
    case returned
}

import FabricCore
import FabricJSON
import FabricNotify
import FabricProtocol
import FabricTestTime
import FabricVoIP
import Testing

/// The system ring (`RingDecider`, PN 1.9) and the in-app ring mirror (`CallSessionRegistry`'s presentation, ES 1.6.7)
/// agree on whether an invite rings and for how long (R149): both read `InviteLiveness`, so the mirror never shows what
/// the system ring suppresses and never refuses an invite the system ring rang for.
@Suite struct RingMirrorAgreementTests {
    /// For each row (public room, too little left, unknown age, clamped age, a wait for the key) the decider rings iff the
    /// registry presents the invite, and a presented invite expires exactly when the ring's remaining time has passed.
    @Test(arguments: [
        AgreementCase(joinRule: .notPublic, lifetime: 60_000, age: 2_000, since: .zero),
        AgreementCase(joinRule: .public, lifetime: 60_000, age: 2_000, since: .zero),
        AgreementCase(joinRule: .notPublic, lifetime: 15_000, age: 6_000, since: .zero),
        AgreementCase(joinRule: .notPublic, lifetime: 15_000, age: 5_000, since: .zero),
        AgreementCase(joinRule: .notPublic, lifetime: 90_000, age: nil, since: .zero),
        AgreementCase(joinRule: .notPublic, lifetime: 90_000, age: 61_000, since: .zero),
        AgreementCase(joinRule: .notPublic, lifetime: 90_000, age: nil, since: .seconds(55)),
        AgreementCase(joinRule: .notPublic, lifetime: 600_000, age: 0, since: .seconds(3)),
    ])
    func ringDeciderAndTheMirrorAgree(_ example: AgreementCase) async throws {
        // Arrange
        let time = ManualTimeSource()
        let registry = CallSessionRegistry(
            ownUser: try UserId("@me:fabric.test"), engine: UnusedEngine(), sender: UnusedSender(), iceServers: NoServers(), time: time.timeSource)
        let room = try RoomId("!agree:fabric.test")
        let age = EventAge.atReceipt(reportedMilliseconds: example.age, window: .unobserved)
        let decision = RingDecider.decide(
            RingInputs(
                direction: .incoming, invitee: .ownUser, joinRule: example.joinRule, push: .notifies, settlement: .open, arrival: .live,
                age: age, lifetime: .milliseconds(example.lifetime), sinceReceipt: example.since, busy: .idle))

        // Act
        await registry.receive(try example.invite(), in: room, age: age, sinceReceipt: example.since, joinRule: example.joinRule)
        let presented = !(await registry.sessions().isEmpty)
        let ring: Duration? =
            switch decision {
            case .ring(let remaining): remaining
            case .waiting, .noRing, .stop: nil
            }
        var beforeEnd = presented
        var endedAtRemaining = false
        if let ring {
            await time.advance(by: ring - .milliseconds(1))
            await registry.fireDueTimers()
            beforeEnd = !(await registry.sessions().isEmpty)
            await time.advance(by: .milliseconds(1))
            await registry.fireDueTimers()
            endedAtRemaining = await registry.sessions().isEmpty
        }

        // Assert
        #expect(presented == (ring != nil))
        #expect(beforeEnd == presented)
        #expect(endedAtRemaining == (ring != nil))
    }
}

/// One invite and the room it arrives in.
struct AgreementCase: Sendable, CustomTestStringConvertible {
    /// The room's join rule.
    let joinRule: InviteJoinRule
    /// The invite's lifetime in milliseconds.
    let lifetime: Int64
    /// Its reported age in milliseconds, none when unreported.
    let age: Int64?
    /// The time since receipt.
    let since: Duration

    /// The row's inputs.
    var testDescription: String {
        "\(joinRule) lifetime \(lifetime) ms age \(age.map(String.init) ?? "unknown") since \(since)"
    }

    /// Bob's invite for the account with this lifetime.
    func invite() throws -> CallSignal {
        let content = #"{"call_id":"c1","version":"1","party_id":"BOB","lifetime":\#(lifetime),"invitee":"@me:fabric.test","offer":{"type":"offer","sdp":"v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"}}"#
        let document = try JSONDocument.parse(Array(content.utf8))
        guard case .signal(let signal) = CallSignal.decode(type: "m.call.invite", content: document.root, sender: try UserId("@bob:fabric.test")) else {
            throw AgreementFailure.notAnInvite
        }
        return signal
    }
}

/// Why a row could not be built.
enum AgreementFailure: Error {
    /// The invite content did not decode as an invite.
    case notAnInvite
}

/// An engine a presented invite never reaches: presenting prepares no media.
private struct UnusedEngine: CallMediaEngine {
    /// Never prepares.
    func prepare(_ request: MediaSessionRequest) async throws(CallMediaFailure) -> MediaSessionID { throw .unknownSession }
    /// Never offers.
    func makeOffer(_ session: MediaSessionID, _ restart: IceRestart) async throws(CallMediaFailure) -> SignallingPayload<SessionDescription> {
        throw .unknownSession
    }
    /// Never answers.
    func answer(_ session: MediaSessionID, _ offer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure)
        -> SignallingPayload<SessionDescription>
    {
        throw .unknownSession
    }
    /// Never accepts.
    func accept(_ session: MediaSessionID, _ answer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure) {
        throw .unknownSession
    }
    /// Holds nothing.
    func setHold(_ session: MediaSessionID, _ change: HoldChange) async {}
    /// Adds nothing.
    func addVideo(_ session: MediaSessionID, _ video: AddedVideo) async throws(CallMediaFailure) { throw .unknownSession }
    /// Removes nothing.
    func removeVideo(_ session: MediaSessionID, _ stream: MediaStreamID) async {}
    /// Rolls nothing back.
    func rollback(_ session: MediaSessionID) async {}
    /// Adds nothing.
    func addRemote(_ session: MediaSessionID, _ candidates: SignallingPayload<[IceCandidate]>) async {}
    /// Mutes nothing.
    func setMute(_ session: MediaSessionID, _ track: LocalTrackKind, _ state: MuteState) async {}
    /// Sends no tone.
    func sendTone(_ session: MediaSessionID, _ tone: DialTone) async {}
    /// Shares nothing.
    func shareScreen(_ session: MediaSessionID, _ selection: ScreenShareSelection) async throws(CallMediaFailure) { throw .unknownSession }
    /// Applies nothing.
    func describeRemoteStreams(_ session: MediaSessionID, _ description: RemoteStreamDescription) async {}
    /// A finished stream.
    func events(_ session: MediaSessionID) -> TrackedStream<CallMediaEvent> {
        let finished = TrackedStream<CallMediaEvent>.makeStream()
        finished.continuation.finish()
        return finished.stream
    }
    /// Ends nothing.
    func end(_ session: MediaSessionID) async {}
}

/// A signalling path a presented invite never sends on.
private struct UnusedSender: CallSignalSender {
    /// Accepts and drops.
    func submit(_ signal: OutgoingCallSignal, reporter: CallSignalReporter) async throws(CallSignalFailure) {}
    /// Cancels nothing.
    func cancelPending(_ call: CallKey) async {}
}

/// No ICE servers.
private struct NoServers: IceServerSource {
    /// None.
    func iceServers() async -> [IceServer] { [] }
}

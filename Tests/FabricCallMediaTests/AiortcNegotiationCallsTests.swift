@testable import FabricCallMedia
import FabricCore
import FabricJSON
import FabricTestScratchTesting
import FabricVoIP
import Testing

/// Renegotiation through `m.call.negotiate` between Fabric's session machine and WebRTC engine and the aiortc call peer,
/// an independent implementation of the VoIP module and of WebRTC (spec `m.call.negotiate`; R148, R151, R152, A121;
/// `calls` suite). Fabric holds, upgrades and shares, and the peer's own description of what it applied shows the
/// directions Fabric offered; the peer holds and upgrades, and Fabric honours it and answers.
///
/// Signalling-level: every wait is on an event (the peer's output lines, the registry's updates, a delivery), never on
/// a deadline, and the registry's call timers run on a manual clock (`NegotiationRig`). No frame is generated, so media
/// flow is not observed here; `AiortcMediaCallsTests` covers media between the two stacks.
@Suite(.scratchDirectory, .serialized) struct AiortcNegotiationCallsTests {
    /// Receive-only audio and synthetic video: a video call that captures no device.
    private static let syntheticVideo = CapturePlan(audio: .receiveOnly, video: .synthetic(.frameCounter))
    /// The camera Turn On Camera adds: generated frames, no device.
    private static let camera = CameraSource.synthetic(.frameCounter)

    /// Fabric's Hold Call reaches aiortc as an offer whose receive-only audio is `inactive` and whose sending video is
    /// `sendonly`, which aiortc answers; Resume Call reaches it as `recvonly` and `sendrecv` again, answered as well.
    @Test func fabricHoldAndResumeReachThePeerAsNegotiatedDirections() async throws {
        let outcome = try await NegotiationRig.run { rig in
            // Arrange
            try await rig.connectedCall(capture: Self.syntheticVideo)

            // Act
            let held = await rig.registry.change(.hold, in: rig.room)
            let peerWhileHeld = try await rig.peerCall()
            let resumed = await rig.registry.change(.resume, in: rig.room)
            let peerAfter = try await rig.peerCall()
            let party = try await rig.currentParty()
            return ChangePair(first: held, second: resumed, peerAfterFirst: peerWhileHeld, peerAfterSecond: peerAfter, party: party)
        }

        // Assert
        #expect(outcome.first == .changed)
        #expect(outcome.peerAfterFirst.remoteDirections == ["audio:inactive", "video:sendonly"])
        #expect(outcome.peerAfterFirst.negotiationsAnswered == 1)
        #expect(outcome.second == .changed)
        #expect(outcome.peerAfterSecond.remoteDirections == ["audio:recvonly", "video:sendrecv"])
        #expect(outcome.peerAfterSecond.negotiationsAnswered == 2)
        #expect(outcome.peerAfterSecond.phase == "connected")
        #expect(outcome.party.hold == HoldState.none)
    }

    /// Turn On Camera in a voice call reaches aiortc as an offer with a new sending video section, which aiortc
    /// answers, and Fabric's call becomes a video call with the camera sent.
    @Test func fabricUpgradeReachesThePeerAsASendingVideoSection() async throws {
        let outcome = try await NegotiationRig.run { rig in
            // Arrange
            try await rig.connectedCall()

            // Act
            let upgraded = await rig.registry.change(.turnOnCamera(Self.camera), in: rig.room)
            let peer = try await rig.peerCall()
            let party = try await rig.currentParty()
            return ChangeOutcome(outcome: upgraded, peer: peer, party: party)
        }

        // Assert
        #expect(outcome.outcome == .changed)
        #expect(outcome.peer.remoteDirections == ["audio:recvonly", "video:sendrecv"])
        #expect(outcome.peer.negotiationsAnswered == 1)
        #expect(outcome.party.media == .video)
        #expect(outcome.party.localVideo == .sent)
    }

    /// Sharing during a call with a peer that describes its streams reaches aiortc as an offer with a new sending video
    /// section, described as Fabric's `m.screenshare` stream; Stop Sharing sends `video_muted` first and then reaches
    /// aiortc as an offer that no longer sends that section. aiortc answers both. The screen is the synthetic frame
    /// counter (`ScreenStandIn`), so nothing asks for screen-recording access.
    @Test func fabricShareReachesThePeerAsASecondStreamAndStopSharingStopsSendingIt() async throws {
        let outcome = try await NegotiationRig.run(screen: .syntheticFrames) { rig in
            // Arrange
            try await rig.connectedCall(describing: .described)

            // Act
            let shared = await rig.registry.change(.startSharing(ScreenShareSelection(contentID: "display-1")), in: rig.room)
            let peerSharing = try await rig.peerCall()
            let offer = rig.sender.sent.last { $0.type == "m.call.negotiate" }
            let stopped = await rig.registry.change(.stopSharing, in: rig.room)
            let peerStopped = try await rig.peerCall()
            let party = try await rig.currentParty()
            return ShareOutcome(
                changes: ChangePair(first: shared, second: stopped, peerAfterFirst: peerSharing, peerAfterSecond: peerStopped, party: party),
                screenPurpose: try offer.map { try Self.purpose(of: LocalStream.screenShareID.rawValue, in: $0.content) },
                sentTypes: rig.sender.sent.map(\.type))
        }

        // Assert
        let changes = outcome.changes
        #expect(changes.first == .changed)
        #expect(changes.peerAfterFirst.remoteDirections == ["audio:recvonly", "video:sendrecv"])
        #expect(changes.peerAfterFirst.negotiationsAnswered == 1)
        #expect(outcome.screenPurpose == "m.screenshare")
        #expect(changes.second == .changed)
        #expect(changes.peerAfterSecond.remoteDirections == ["audio:recvonly", "video:recvonly"])
        #expect(changes.peerAfterSecond.negotiationsAnswered == 2)
        #expect(Array(outcome.sentTypes.suffix(2)) == ["m.call.sdp_stream_metadata_changed", "m.call.negotiate"])
        #expect(changes.party.added == nil)
    }

    /// aiortc's own offer turning its audio `sendonly` holds the call on Fabric's side, and Fabric's answer reaches
    /// aiortc; aiortc's later `sendrecv` offer clears the hold and is answered too.
    @Test func peerHoldIsHonouredAndAnswered() async throws {
        let outcome = try await NegotiationRig.run { rig in
            // Arrange
            try await rig.answeredCall()

            // Act
            _ = try await rig.peer.send("negotiate", ["direction": "sendonly"])
            try await rig.sender.delivered("m.call.negotiate", count: 1)
            let held = try await rig.currentParty()
            let peerHeld = try await rig.peerCall()
            _ = try await rig.peer.send("negotiate", ["direction": "sendrecv"])
            try await rig.sender.delivered("m.call.negotiate", count: 2)
            let resumed = try await rig.currentParty()
            let peerResumed = try await rig.peerCall()
            return PeerChangeOutcome(
                changed: held, restored: resumed, peerAfterFirst: peerHeld, peerAfterSecond: peerResumed,
                fabricSent: rig.sender.sent.filter { $0.type == "m.call.negotiate" }.map { Self.descriptionType(of: $0.content) })
        }

        // Assert
        #expect(outcome.changed.hold == .remote)
        #expect(outcome.peerAfterFirst.remoteDirections == ["audio:recvonly"])
        #expect(outcome.restored.hold == HoldState.none)
        #expect(outcome.peerAfterSecond.remoteDirections == ["audio:recvonly"])
        #expect(outcome.peerAfterSecond.negotiationsAnswered == 0)
        #expect(outcome.fabricSent == ["answer", "answer"])
    }

    /// aiortc's own offer adding a video track to the voice call is answered with a receive-only video section, and
    /// Fabric's call shows aiortc's video: the peer sends video, the call is a video call, and the engine reports the
    /// remote video stream.
    @Test func peerUpgradeShowsRemoteVideo() async throws {
        let outcome = try await NegotiationRig.run { rig in
            // Arrange
            try await rig.answeredCall()

            // Act
            _ = try await rig.peer.send("negotiate", ["add_video": true])
            try await rig.sender.delivered("m.call.negotiate", count: 1)
            let party = try await rig.currentParty()
            let peer = try await rig.peerCall()
            let snapshot = try await rig.session { phase in
                guard case .connected(_, let media) = phase else {
                    return false
                }
                return media.remote?.video == 1
            }
            return UpgradeOutcome(party: party, phase: snapshot.phase, peer: peer)
        }

        // Assert
        #expect(outcome.party.remoteSends.video == .sent)
        #expect(outcome.party.media == .video)
        #expect(outcome.peer.remoteDirections == ["audio:recvonly", "video:recvonly"])
        guard case .connected(_, let media) = outcome.phase else {
            Issue.record("the upgraded call is not connected: \(outcome.phase)")
            return
        }
        #expect(media.remote == RemoteStreams(audio: 1, video: 1))
    }

    /// Fabric's hold offer reaching aiortc after its lifetime is ignored there, as the spec asks of the recipient: aiortc
    /// answers nothing, and once the 90 s lifetime passes on Fabric's call clock the hold is undone and its waiter told.
    @Test func expiredHoldIsIgnoredByThePeerAndUndoneByFabric() async throws {
        let outcome = try await NegotiationRig.run { rig in
            // Arrange
            try await rig.connectedCall()
            rig.sender.expireNext("m.call.negotiate")
            let holding = await rig.registry.requestChange(.hold, in: rig.room)
            try await rig.sender.delivered("m.call.negotiate", count: 1)

            // Act
            let peer = try await rig.peerCall()
            let beforeLifetime = await holding.settledOutcome()
            await rig.advance(.seconds(90))
            let afterLifetime = await holding.settledOutcome()
            let party = try await rig.currentParty()
            return ExpiryOutcome(peer: peer, beforeLifetime: beforeLifetime, afterLifetime: afterLifetime, party: party)
        }

        // Assert
        #expect(outcome.peer.negotiationsAnswered == 0)
        #expect(outcome.peer.remoteDirections.isEmpty)
        #expect(outcome.beforeLifetime == nil)
        #expect(outcome.afterLifetime == .failed(.negotiationFailed))
        #expect(outcome.party.hold == HoldState.none)
    }

    /// The `purpose` the `sdp_stream_metadata` of `content` gives `stream`.
    private static func purpose(of stream: String, in content: JSONValue) throws -> String {
        let document = try JSONDocument.parse(content.encoded())
        return try document.root.member("sdp_stream_metadata").member(JSONKey(stream)).decode(String.self, at: "purpose")
    }

    /// The description type of an `m.call.negotiate` content, `unreadable` when it has none.
    private static func descriptionType(of content: JSONValue) -> String {
        guard let document = try? JSONDocument.parse(content.encoded()),
            let type = try? document.root.member("description").decode(String.self, at: "type")
        else {
            return "unreadable"
        }
        return type
    }
}

/// Two changes Fabric made, what the peer reported after each, and Fabric's party at the end.
private struct ChangePair: Sendable {
    /// The first change's outcome.
    let first: MediaChangeOutcome
    /// The second change's outcome.
    let second: MediaChangeOutcome
    /// The peer after the first.
    let peerAfterFirst: PeerCall
    /// The peer after the second.
    let peerAfterSecond: PeerCall
    /// Fabric's party at the end.
    let party: ConnectedParty
}

/// One change Fabric made, the peer after it, and Fabric's party.
private struct ChangeOutcome: Sendable {
    /// The change's outcome.
    let outcome: MediaChangeOutcome
    /// The peer after it.
    let peer: PeerCall
    /// Fabric's party.
    let party: ConnectedParty
}

/// A share and its stop, with the purpose Fabric described the screen stream with and every event it sent.
private struct ShareOutcome: Sendable {
    /// Both changes.
    let changes: ChangePair
    /// The screen stream's purpose in the share's offer, when it was sent.
    let screenPurpose: String?
    /// The event types Fabric sent, in order.
    let sentTypes: [String]
}

/// Two changes the peer made, Fabric's party after each, the peer after each, and Fabric's negotiate description types.
private struct PeerChangeOutcome: Sendable {
    /// Fabric's party after the first.
    let changed: ConnectedParty
    /// Fabric's party after the second.
    let restored: ConnectedParty
    /// The peer after Fabric's first answer reached it.
    let peerAfterFirst: PeerCall
    /// The peer after Fabric's second answer reached it.
    let peerAfterSecond: PeerCall
    /// The description types of Fabric's `m.call.negotiate` events.
    let fabricSent: [String]
}

/// Fabric's call after the peer's upgrade, and the peer once Fabric's answer reached it.
private struct UpgradeOutcome: Sendable {
    /// Fabric's party once its answer reached the peer.
    let party: ConnectedParty
    /// Fabric's phase once the engine reported the peer's video.
    let phase: CallSessionPhase
    /// The peer.
    let peer: PeerCall
}

/// An expired hold: the peer after its delivery, the outcome before and after the lifetime, and Fabric's party.
private struct ExpiryOutcome: Sendable {
    /// The peer after the delivery.
    let peer: PeerCall
    /// The outcome before the lifetime passed.
    let beforeLifetime: MediaChangeOutcome?
    /// The outcome after it, once the deadline was applied.
    let afterLifetime: MediaChangeOutcome?
    /// Fabric's party at the end.
    let party: ConnectedParty
}

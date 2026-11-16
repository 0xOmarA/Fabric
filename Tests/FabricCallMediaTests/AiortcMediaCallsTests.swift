@testable import FabricCallMedia
import FabricCore
import FabricJSON
import FabricTestScratchTesting
@testable import FabricVoIP
import Testing

/// Fabric's session machine and WebRTC engine against the aiortc call peer, an independent implementation of the
/// VoIP module and of WebRTC (ES E7, 4.1 "Call media"; `calls` suite). Fabric captures no device: audio is
/// receive-only and video is the synthetic frame-counter picture (E5), and the engine plays the received audio through
/// the silent audio device, never the Mac's speakers. Every wait is on an event (`CallRig`): a peer
/// line, a registry change, a submission or a remote frame; Fabric draws one synthetic frame per frame aiortc's video
/// delivers, so no test reads or waits on the real clock.
@Suite(.scratchDirectory, .serialized) struct AiortcMediaCallsTests {
    /// The capture of every Fabric call that sends video.
    private static let syntheticVideo = CapturePlan(audio: .receiveOnly, video: .synthetic(.frameCounter))

    /// A video call from Fabric to aiortc: aiortc decodes Fabric's frame counters in order, Fabric decodes
    /// aiortc's, and aiortc's 440 Hz tone reaches Fabric with an audio level above zero. The tone is played into the
    /// silent audio device, which records that it would have played audible samples and that nothing was recorded.
    @Test func aiortcPeerExchangesVideoBothWaysAndSendsAudio() async throws {
        let outcome = try await CallRig.run { rig in
            // Arrange
            _ = try await rig.peer.send("configure", ["auto_answer": true, "send_video": true])

            // Act
            let call = try await rig.registry.startCall(
                in: rig.room, target: .anyMember, media: .video, capture: Self.syntheticVideo)
            let media = try await rig.mediaSession(of: call)
            let fabricFrames = try await rig.readableFrames(10, of: media)
            let peerFrames = try await rig.peer.send("expect_video_frames", ["count": 10])
            let audio = try await rig.heardAudio(of: media)
            let phase = try await rig.session { if case .connected = $0 { true } else { false } }.phase
            let devices = await rig.engine.audioDevices()
            return MediaOutcome(
                fabricCounters: fabricFrames, peerCounters: try peerFrames.decode([Int64].self, at: "counters"),
                audio: audio, phase: phase, devices: devices)
        }

        // Assert
        #expect(outcome.fabricCounters.count == 10)
        #expect(outcome.fabricCounters == outcome.fabricCounters.sorted())
        #expect(Set(outcome.fabricCounters).count == 10)
        #expect(outcome.peerCounters.count == 10)
        #expect(outcome.peerCounters == outcome.peerCounters.sorted())
        #expect(Set(outcome.peerCounters).count == 10)
        #expect(outcome.audio.packetsReceived > 0)
        guard case .silent(let silent) = outcome.devices else {
            Issue.record("the engine played through \(outcome.devices), not the silent device")
            return
        }
        #expect(silent.playedFrames > 0)
        #expect(silent.loudestPlayed > 0)
        #expect(silent.recordedFrames == 0)
        guard case .connected(_, let media) = outcome.phase else {
            Issue.record("expected a connected call, got \(outcome.phase)")
            return
        }
        #expect(media.remote == RemoteStreams(audio: 1, video: 1))
    }

    /// aiortc places a video call and Fabric answers it with no camera and no microphone (V7): Fabric's answer
    /// receives audio and video only, aiortc's frames reach Fabric, and aiortc negotiated sending video only
    /// and received no video packet.
    @Test func videoInviteAnsweredWithoutCameraHasRecvOnlyVideo() async throws {
        let outcome = try await CallRig.run { rig in
            // Arrange
            _ = try await rig.peer.send(
                "call", ["room": .string(CallRig.roomText), "video": true, "invitee": .string(CallRig.fabricUser)])
            let invite = try await rig.session { if case .incoming = $0 { true } else { false } }

            // Act
            await rig.registry.answer(in: rig.room, capture: CapturePlan(audio: .receiveOnly, video: .none))
            let media = try await rig.mediaSession(of: invite.call)
            let fabricFrames = try await rig.readableFrames(10, of: media)
            _ = try await rig.peerCall(in: "connected", .any)
            let peerStats = try await rig.peer.send("stats")
            let answer = try #require(rig.sender.sent.first { $0.type == "m.call.answer" })
            return AnswerOutcome(
                answerSections: try SDPSection.sections(ofContent: answer.content, description: "answer"),
                fabricCounters: fabricFrames,
                peerVideoDirection: try peerStats.member("transceivers").elements()
                    .first { try $0.decode(String.self, at: "kind") == "video" }
                    .map { try $0.decode(String.self, at: "current_direction") } ?? "absent",
                peerVideoPacketsIn: try peerStats.member("inbound_packets").decode(Int64.self, at: "video"))
        }

        // Assert
        #expect(outcome.answerSections == [SDPSection(kind: "audio", direction: "recvonly"), SDPSection(kind: "video", direction: "recvonly")])
        #expect(outcome.fabricCounters.count == 10)
        #expect(outcome.fabricCounters == outcome.fabricCounters.sorted())
        #expect(outcome.peerVideoDirection == "sendonly")
        #expect(outcome.peerVideoPacketsIn == 0)
    }

    /// Fabric and aiortc call each other at once, each invite out before the other's arrives (spec glare): both
    /// sides keep the call with the lesser `call_id` by bytes, the other side hangs up its own, and media flows
    /// both ways on the survivor. aiortc's call ID is chosen below (`0`) or above (25 × `z`) any Fabric call ID.
    @Test(arguments: GlareSide.allCases)
    func simultaneousInvitesConvergeOnLesserCallWithTwoWayMedia(peerSide: GlareSide) async throws {
        let outcome = try await CallRig.run { rig in
            // Arrange
            rig.sender.hold()
            rig.inbound.hold()
            let own = try await rig.registry.startCall(
                in: rig.room, target: .anyMember, media: .video, capture: Self.syntheticVideo)
            try await rig.sender.submitted("m.call.invite", count: 1)
            _ = try await rig.peer.send(
                "glare_invite", ["room": .string(CallRig.roomText), "call_id": .string(peerSide.callID), "video": true])
            _ = try await rig.peer.waitForEvent(named: "signal") { (try? $0.decode(String.self, at: "type")) == "m.call.invite" }

            // Act
            rig.inbound.open()
            try await rig.sender.release()
            let survivor = try await rig.session { if case .connected = $0 { true } else { false } }
            let media = try #require(survivor.phase.mediaSession)
            let fabricFrames = try await rig.readableFrames(10, of: media)
            let peerFrames = try await rig.peer.send("expect_video_frames", ["count": 10])
            let peerCall = try await rig.peerCall(in: "connected", .any)
            let peerState = try await rig.peer.send("state")
            return GlareOutcome(
                own: own.call.rawValue, fabricSurvivor: survivor.call.call.rawValue,
                peerSurvivor: try peerCall.decode(String.self, at: "call_id"),
                fabricHangups: try rig.sender.sent.filter { $0.type == "m.call.hangup" }.map { try Self.callID(of: $0.content) },
                peerEnded: try peerState.member("history").elements().map { try $0.decode(String.self, at: "call_id") },
                fabricCounters: fabricFrames.count, peerCounters: try peerFrames.decode([Int64].self, at: "counters").count)
        }

        // Assert
        let lesser = Array(outcome.own.utf8).lexicographicallyPrecedes(Array(peerSide.callID.utf8)) ? outcome.own : peerSide.callID
        #expect(lesser == (peerSide == .lesser ? peerSide.callID : outcome.own))
        #expect(outcome.fabricSurvivor == lesser)
        #expect(outcome.peerSurvivor == lesser)
        #expect(outcome.fabricHangups == (peerSide == .lesser ? [outcome.own] : []))
        #expect(outcome.peerEnded == (peerSide == .lesser ? [] : [peerSide.callID]))
        #expect(outcome.fabricCounters == 10)
        #expect(outcome.peerCounters == 10)
    }

    /// Hanging up a connected video call releases everything the session held: the synthetic capture stops,
    /// the remote track wrappers go, and the power assertion macOS listed for this process during the call is
    /// gone (V10; checked with `pmset`, not with the engine's own word).
    @Test func endedCallReleasesCaptureAndPowerActivity() async throws {
        let outcome = try await CallRig.run { rig in
            // Arrange
            let call = try await rig.registry.startCall(
                in: rig.room, target: .anyMember, media: .video, capture: Self.syntheticVideo)
            let media = try await rig.mediaSession(of: call)
            _ = try await rig.readableFrames(5, of: media)
            _ = try await rig.session { if case .connected = $0 { true } else { false } }
            let during = await rig.engine.resources()
            let assertionsDuring = try PowerAssertions.held(named: rig.powerReason)

            // Act
            let activity = try await rig.hangUpAndSettle(call)
            let peerEnd = try await rig.peerCall(in: "ended", .call(call))
            let after = await rig.engine.resources()
            let assertionsAfter = try PowerAssertions.held(named: rig.powerReason)
            return ReleaseOutcome(
                during: during, activity: activity, after: after, assertionsDuring: assertionsDuring,
                assertionsAfter: assertionsAfter, peerEndReason: try peerEnd.decode(String.self, at: "end_reason"))
        }

        // Assert
        #expect(outcome.during == EngineResources(sessions: 1, runningCaptures: 1, powerActivities: 1, retainedRemoteVideoTracks: 1))
        #expect(outcome.assertionsDuring == ["PreventUserIdleDisplaySleep", "PreventUserIdleSystemSleep"])
        #expect(outcome.activity == .quiescent)
        #expect(outcome.after == .idle)
        #expect(outcome.assertionsAfter.isEmpty)
        #expect(outcome.peerEndReason == "user_hangup")
    }

    /// aiortc trickles its candidates the way a client that trickles does (v1.19 `m.call.candidates`): its invite or
    /// answer carries no `a=candidate` line, and its candidates follow in `m.call.candidates` events after it. Fabric as
    /// callee holds the caller's candidates while the invite rings and adds them once its answer is made; as caller it
    /// adds the callee's candidates that arrive after the answer. Fabric answers only once the invite's candidates are
    /// held, so the held ones are what its answer adds. Media flows both ways, and the remote candidate of
    /// Fabric's selected pair is one aiortc signalled (`host`), not one WebRTC learnt only from aiortc's connectivity
    /// checks (`prflx`), which is what a call reaches when Fabric drops the trickled candidates: the checks alone still
    /// connect two hosts on one Mac, but a caller behind a NAT would never be reached.
    @Test(arguments: TrickleSide.allCases)
    func trickledCandidatesFromThePeerAreAddedAndMediaFlows(fabricSide: TrickleSide) async throws {
        let outcome = try await CallRig.run { rig in
            // Arrange
            _ = try await rig.peer.send("configure", ["auto_answer": true, "send_video": true, "trickle": true])

            // Act
            let media: MediaSessionID
            switch fabricSide {
            case .callee:
                _ = try await rig.peer.send(
                    "call", ["room": .string(CallRig.roomText), "video": true, "invitee": .string(CallRig.fabricUser)])
                let invite = try await rig.session { phase in
                    guard case .incoming(let incoming) = phase else {
                        return false
                    }
                    return !incoming.buffered.isEmpty
                }
                await rig.registry.answer(in: rig.room, capture: Self.syntheticVideo)
                media = try await rig.mediaSession(of: invite.call)
            case .caller:
                let call = try await rig.registry.startCall(
                    in: rig.room, target: .anyMember, media: .video, capture: Self.syntheticVideo)
                media = try await rig.mediaSession(of: call)
            }
            let fabricFrames = try await rig.readableFrames(10, of: media)
            let peerFrames = try await rig.peer.send("expect_video_frames", ["count": 10])
            let candidateTypes = try await rig.signalledRemoteCandidateTypes(of: media, withinFrames: 50)
            let peerDescription = try await rig.peer.waitForEvent(named: "signal") { data in
                let type = try? data.decode(String.self, at: "type")
                return type == "m.call.invite" || type == "m.call.answer"
            }
            let peerCandidateEvents = try await rig.peer.waitForEvent(named: "signal") {
                (try? $0.decode(String.self, at: "type")) == "m.call.candidates"
            }
            return TrickleOutcome(
                fabricFrames: fabricFrames.count, peerFrames: try peerFrames.decode([Int64].self, at: "counters").count,
                candidateTypes: candidateTypes,
                peerDescriptionHasCandidates: Self.text(of: peerDescription).contains("a=candidate:"),
                peerTrickled: Self.text(of: peerCandidateEvents).contains("candidate:"))
        }

        // Assert
        #expect(outcome.peerDescriptionHasCandidates == false)
        #expect(outcome.peerTrickled)
        #expect(outcome.fabricFrames == 10)
        #expect(outcome.peerFrames == 10)
        #expect(outcome.candidateTypes == ["host"])
    }

    /// The raw JSON text of `view`.
    private static func text(of view: JSONView) -> String {
        String(decoding: view.raw.bytes, as: UTF8.self)
    }

    /// The `call_id` of an event content.
    private static func callID(of content: JSONValue) throws -> String {
        try JSONDocument.parse(content.encoded()).root.decode(String.self, at: "call_id")
    }
}

/// Which side of Fabric's call ID aiortc's glare call sits on.
enum GlareSide: String, CaseIterable, Sendable {
    /// aiortc's call ID sorts before any Fabric call ID: aiortc's call survives.
    case lesser
    /// aiortc's call ID sorts after any Fabric call ID: Fabric's call survives.
    case greater

    /// The call ID aiortc invites with.
    var callID: String {
        switch self {
        case .lesser: "0"
        case .greater: String(repeating: "z", count: 25)
        }
    }
}

/// What the answer test observed.
private struct AnswerOutcome: Sendable {
    /// The sections of Fabric's answer.
    let answerSections: [SDPSection]
    /// Counters Fabric decoded from aiortc's frames.
    let fabricCounters: [UInt16]
    /// aiortc's negotiated video direction.
    let peerVideoDirection: String
    /// Video packets aiortc received.
    let peerVideoPacketsIn: Int64
}

/// What the glare test observed.
private struct GlareOutcome: Sendable {
    /// Fabric's own call ID.
    let own: String
    /// The call Fabric is connected in.
    let fabricSurvivor: String
    /// The call aiortc is connected in.
    let peerSurvivor: String
    /// The calls Fabric hung up.
    let fabricHangups: [String]
    /// The calls aiortc ended.
    let peerEnded: [String]
    /// Readable frames at Fabric.
    let fabricCounters: Int
    /// Readable frames at aiortc.
    let peerCounters: Int
}

/// What the release test observed.
private struct ReleaseOutcome: Sendable {
    /// Engine resources while connected.
    let during: EngineResources
    /// What the registry held once the hangup settled.
    let activity: RegistryActivity
    /// Engine resources after the hangup.
    let after: EngineResources
    /// The types of this engine's power assertions listed by `pmset` while connected.
    let assertionsDuring: [String]
    /// The same after the hangup.
    let assertionsAfter: [String]
    /// Why aiortc's call ended.
    let peerEndReason: String
}

/// Which side of a call Fabric takes against a peer that trickles.
enum TrickleSide: String, CaseIterable, Sendable {
    /// aiortc invites and trickles after its invite.
    case callee
    /// Fabric invites and aiortc trickles after its answer.
    case caller
}

/// What the trickle test observed.
private struct TrickleOutcome: Sendable {
    /// Readable frames Fabric decoded.
    let fabricFrames: Int
    /// Counters aiortc decoded.
    let peerFrames: Int
    /// The remote candidate types of Fabric's selected pairs.
    let candidateTypes: [String]
    /// Whether aiortc's invite or answer still carried a candidate.
    let peerDescriptionHasCandidates: Bool
    /// Whether aiortc sent a candidate in `m.call.candidates`.
    let peerTrickled: Bool
}

/// What the two-way media test observed.
private struct MediaOutcome: Sendable {
    /// Counters Fabric decoded from aiortc's frames.
    let fabricCounters: [UInt16]
    /// Counters aiortc decoded from Fabric's frames.
    let peerCounters: [Int64]
    /// aiortc's audio at Fabric.
    let audio: InboundAudio
    /// The phase of Fabric's session.
    let phase: CallSessionPhase
    /// The engine's audio devices and what the silent one played and recorded.
    let devices: EngineAudioReading
}

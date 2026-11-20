@testable import FabricCallMedia
import FabricCore
import FabricJSON
import FabricTestScratchTesting
import FabricVoIP
import Testing

/// Keypad tones (v1.19 `voip_events.md` "DTMF": "Matrix clients can send DTMF as specified by WebRTC") from Fabric's
/// session machine and WebRTC engine to the aiortc call peer, whose own RFC 4733 reader decodes them (`ToneReader` in
/// `call_peer.py`), so the oracle is independent of Fabric and of WebRTC (`calls` suite). Fabric's audio is the silent
/// device's synthetic tone (`.syntheticMicrophone`, a suite bundle's policy): a sending audio track with no microphone,
/// no speaker and no prompt. The calls carry synthetic video both ways because the rig moves the engine's clock one
/// frame per frame aiortc delivers (`CallRig`), and the silent device records, and WebRTC sends the tones' RTP, only as
/// that clock moves.
@Suite(.scratchDirectory, .serialized) struct AiortcToneCallsTests {
    /// A call that sends audio from the silent device's tone and the synthetic frame-counter picture.
    private static let sendingAudio = CapturePlan(audio: .microphone, video: .synthetic(.frameCounter))

    /// aiortc accepts telephone tones: once the call connects Fabric reports that its audio carries them, and the
    /// keypad's tones arrive at aiortc as RFC 4733 events in the order they were pressed. The peer answers once it
    /// has the invite, and the test opens the keypad after hearing audio, using the same fresh read as the More menu.
    @Test func keypadTonesReachAiortcInTheOrderPressed() async throws {
        let outcome = try await CallRig.run(captureAccess: .syntheticMicrophone) { rig in
            // Arrange
            let call = try await Self.answerAndHearAudio(in: rig, acceptTones: true)
            _ = try await rig.session("the connected call") { if case .connected = $0 { true } else { false } }
            try #require(await rig.registry.recheckKeypad(in: rig.room) == .available)
            _ = try await rig.session("the connected call with a keypad") { phase in
                guard case .connected(_, let media) = phase else {
                    return false
                }
                return media.keypad == .available
            }

            // Act
            for tone in [DialTone.one, .pound, .five, .star, .zero] {
                await rig.registry.sendTone(tone, in: rig.room)
            }
            let heard = try await rig.peer.send("expect_tones", ["count": 5, "call_id": .string(call.call.rawValue)])
            return try heard.decode(String.self, at: "tones")
        }

        // Assert
        #expect(outcome == "1#5*0")
    }

    /// aiortc as shipped negotiates no `telephone-event` codec: with the call connected and Fabric's audio heard at
    /// aiortc, WebRTC cannot send it a tone, and both the engine and the session read the keypad unavailable, so the
    /// window never offers a keypad that cannot work.
    @Test func aiortcWithoutTelephoneEventIsNeverOfferedTheKeypad() async throws {
        let outcome = try await CallRig.run(captureAccess: .syntheticMicrophone) { rig in
            // Arrange
            let call = try await Self.answerAndHearAudio(in: rig, acceptTones: false)
            let media = try await rig.mediaSession(of: call)

            // Act
            let engine = await rig.engine.sessions[media]?.keypad
            let snapshot = try await rig.session("the connected call without telephone events") { if case .connected = $0 { true } else { false } }
            return ToneAbsence(engine: engine, phase: snapshot.phase)
        }

        // Assert
        #expect(outcome.engine == .unavailable)
        guard case .connected(_, let media) = outcome.phase else {
            Issue.record("expected a connected call, got \(outcome.phase)")
            return
        }
        #expect(media.keypad == .unavailable)
    }

    /// Lets the peer receive the invite before answering it, then waits for it to decode the call's audio.
    private static func answerAndHearAudio(in rig: CallRig, acceptTones: Bool) async throws -> CallKey {
        _ = try await rig.peer.send("configure", ["auto_answer": false, "send_video": true, "accept_tones": .bool(acceptTones)])
        let call = try await rig.registry.startCall(in: rig.room, target: .anyMember, media: .video, capture: sendingAudio)
        _ = try await rig.peerCall(in: "ringing", .call(call))
        _ = try await rig.peer.send("answer", ["call_id": .string(call.call.rawValue)])
        _ = try await rig.peer.waitForEvent(named: "audio_heard") {
            (try? $0.decode(String.self, at: "call_id")) == call.call.rawValue
        }
        return call
    }
}

/// What a call without telephone tones showed.
private struct ToneAbsence: Sendable {
    /// The engine's own reading of whether the session's audio carries tones.
    let engine: KeypadAvailability?
    /// The session's phase.
    let phase: CallSessionPhase
}

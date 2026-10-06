@testable import FabricCallMedia
import FabricCore
import FabricProtocol
import FabricVoIP
import Testing
import WebRTC

/// The engine's translation of signalling into WebRTC objects: candidates, descriptions and ICE servers.
@Suite struct EngineSignallingTests {
    /// A candidate line with the `a=` prefix some clients send reaches WebRTC without it, with its mid and index.
    @Test func candidateLineLosesItsAttributePrefix() {
        // Arrange
        let wire = IceCandidate(
            candidate: "a=candidate:1 1 udp 2122260223 192.0.2.7 51000 typ host", sdpMid: "0", sdpMLineIndex: 0)

        // Act
        let translated = EngineSignalling.remoteCandidate(SignallingPayload(wire))

        // Assert
        guard case .candidate(let candidate) = translated else {
            Issue.record("expected a candidate, got \(translated)")
            return
        }
        #expect(candidate.sdp == "candidate:1 1 udp 2122260223 192.0.2.7 51000 typ host")
        #expect(candidate.sdpMid == "0")
        #expect(candidate.sdpMLineIndex == 0)
    }

    /// The empty candidate is the end-of-candidates marker, and a candidate naming no media section (no mid,
    /// an index beyond `Int32`) cannot be placed; neither reaches WebRTC.
    @Test func markerAndSectionlessCandidatesAreNotHandedToWebRTC() {
        // Arrange
        let marker = SignallingPayload<IceCandidate>.endOfCandidates
        let sectionless = SignallingPayload(
            IceCandidate(candidate: "candidate:1 1 udp 1 192.0.2.7 1 typ host", sdpMid: nil, sdpMLineIndex: 1 << 40))

        // Act
        let translated = [EngineSignalling.remoteCandidate(marker), EngineSignalling.remoteCandidate(sectionless)]

        // Assert
        guard case .endOfCandidates = translated[0], case .unplaceable = translated[1] else {
            Issue.record("expected the marker and an unplaceable candidate, got \(translated)")
            return
        }
    }

    /// Offers, answers and provisional answers map to WebRTC's types; any other type fails negotiation instead
    /// of reaching WebRTC.
    @Test func descriptionTypesMapToWebRTCOrFailNegotiation() throws {
        // Arrange
        let offer = SignallingPayload(SessionDescription(type: .offer, sdp: "v=0\r\n"))
        let provisional = SignallingPayload(SessionDescription(type: .unknown("pranswer"), sdp: "v=0\r\n"))
        let rollback = SignallingPayload(SessionDescription(type: .unknown("rollback"), sdp: ""))

        // Act
        let types = [try EngineSignalling.webRTCDescription(offer).type, try EngineSignalling.webRTCDescription(provisional).type]
        let failure = #expect(throws: CallMediaFailure.self) {
            try EngineSignalling.webRTCDescription(rollback)
        }

        // Assert
        #expect(types == [.offer, .prAnswer])
        #expect(failure == .negotiationFailed(EngineMessage("unsupported session description type")))
    }

    /// ICE servers keep their validated URIs; a TURN entry carries the homeserver's username and password.
    @Test func iceServersCarryTheirUrisAndTurnCredentials() throws {
        // Arrange
        let stun = IceServer(uris: [try IceServerURI(validating: "stun:stun.fabric.test:3478")], credential: .none)
        let turn = IceServer(
            uris: [try IceServerURI(validating: "turn:turn.fabric.test?transport=udp")],
            credential: .turn(IceCredential(username: "1700000000:@a:fabric.test", password: Passphrase("hmac"))))

        // Act
        let configuration = EngineSignalling.configuration(iceServers: [stun, turn])

        // Assert
        #expect(configuration.sdpSemantics == .unifiedPlan)
        #expect(configuration.iceServers.map(\.urlStrings) == [["stun:stun.fabric.test:3478"], ["turn:turn.fabric.test?transport=udp"]])
        #expect(configuration.iceServers.map(\.username) == [nil, "1700000000:@a:fabric.test"])
        #expect(configuration.iceServers.map(\.credential) == [nil, "hmac"])
    }
}

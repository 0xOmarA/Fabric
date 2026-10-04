import FabricJSON
import FabricProtocol
import FabricVoIP
import Testing

/// The SDP operations the session machine needs without reading the SDP itself (ES 1.6.3, 1.6.4).
@Suite struct SignallingPayloadTests {
    /// An offer's media kind follows its video section: sending video is a video call; a disabled (port 0),
    /// `recvonly` or absent video section is a voice call; CRLF and LF line ends read the same.
    @Test(arguments: [
        MediaCase(sdp: CallContent.sdp(video: true), media: .video),
        MediaCase(sdp: CallContent.sdp(video: true).replacingCRLF(), media: .video),
        MediaCase(sdp: CallContent.sdp(video: false), media: .voice),
        MediaCase(sdp: CallContent.sdp(video: true).replacing("m=video 9", with: "m=video 0"), media: .voice),
        MediaCase(sdp: CallContent.sdp(video: true).replacing("a=mid:1\r\na=sendrecv", with: "a=mid:1\r\na=recvonly"), media: .voice),
        MediaCase(sdp: "v=0\r\na=sendonly\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\n", media: .video),
    ])
    func offeredMediaFollowsTheSendingVideoSection(_ example: MediaCase) {
        // Arrange
        let offer = SignallingPayload(SessionDescription(type: .offer, sdp: example.sdp))

        // Act
        let media = offer.offeredMedia

        // Assert
        #expect(media == example.media)
    }

    /// Early candidates are written into their media section, found by index or by `a=mid`; a candidate whose
    /// section does not exist and the end marker are returned unplaced; the line ends are kept.
    @Test func embeddingPlacesCandidatesInTheirSectionsAndReturnsTheRest() {
        // Arrange
        let offer = SignallingPayload(SessionDescription(type: .offer, sdp: CallContent.sdp(video: true)))
        let byIndex = SignallingPayload(IceCandidate(candidate: "candidate:1 1 udp 1 192.0.2.1 5000 typ host", sdpMLineIndex: 0))
        let byMid = SignallingPayload(IceCandidate(candidate: "candidate:2 1 udp 1 192.0.2.2 5000 typ host", sdpMid: "1"))
        let lost = SignallingPayload(IceCandidate(candidate: "candidate:3 1 udp 1 192.0.2.3 5000 typ host", sdpMid: "9", sdpMLineIndex: 7))

        // Act
        let embedded = offer.embedding([byIndex, byMid, lost, .endOfCandidates])
        let lines = embedded.description.revealForEngine().sdp.split(separator: "\r\n").map(String.init)

        // Assert
        #expect(embedded.unplaced == [lost, .endOfCandidates])
        #expect(lines.firstIndex(of: "a=candidate:1 1 udp 1 192.0.2.1 5000 typ host") == 8)
        #expect(lines.firstIndex(of: "a=candidate:2 1 udp 1 192.0.2.2 5000 typ host") == 13)
        #expect(embedded.description.revealForEngine().sdp.hasSuffix("a=sendrecv\r\na=candidate:2 1 udp 1 192.0.2.2 5000 typ host\r\n"))
    }

    /// An outgoing signal always carries `version` `"1"` and the device's `party_id`.
    @Test func outgoingSignalsCarryVersionOneAndTheParty() {
        // Arrange
        let call = CallKey(room: TestIDs.room("r"), call: TestIDs.call("c1"))
        let signal = OutgoingCallSignal(call: call, party: TestIDs.party("ALICEPTY"), kind: .hangup(.userHangup))

        // Act
        let draft = signal.revealForSending()

        // Assert
        #expect(draft.type == "m.call.hangup")
        #expect(draft.content == ["call_id": "c1", "version": "1", "party_id": "ALICEPTY", "reason": "user_hangup"])
    }
}

/// One media detection example.
struct MediaCase: Sendable, CustomTestStringConvertible {
    /// The SDP.
    let sdp: String
    /// The expected media.
    let media: CallMedia

    /// The expected media and the SDP's video line.
    var testDescription: String {
        "\(media) " + (sdp.split(separator: "\r\n").first { $0.hasPrefix("m=video") }.map(String.init) ?? "no video")
    }
}

extension String {
    /// The text with every CRLF replaced by LF.
    func replacingCRLF() -> String {
        String(map { $0 == "\r\n" ? "\n" : $0 })
    }
}

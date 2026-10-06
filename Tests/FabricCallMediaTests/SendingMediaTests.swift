@testable import FabricCallMedia
import Testing

/// Counting the sections of a session description that send media (RFC 8866 direction rules).
@Suite struct SendingMediaTests {
    /// Sections send by default, a section's own attribute overrides the session's, and a rejected section
    /// (port 0) never sends.
    @Test func sectionDirectionsAndRejectedSectionsAreCounted() {
        // Arrange
        let sdp = [
            "v=0", "o=- 1 1 IN IP4 127.0.0.1", "s=-", "t=0 0", "a=recvonly",
            "m=audio 9 UDP/TLS/RTP/SAVPF 111", "a=sendrecv",
            "m=video 9 UDP/TLS/RTP/SAVPF 96", "a=sendonly",
            "m=video 0 UDP/TLS/RTP/SAVPF 96", "a=sendrecv",
            "m=audio 9 UDP/TLS/RTP/SAVPF 111",
        ].joined(separator: "\r\n")

        // Act
        let sending = SendingMedia(sdp: sdp)

        // Assert
        #expect(sending == SendingMedia(audio: 1, video: 1))
    }

    /// Without any direction attribute every live section sends; an empty description sends nothing.
    @Test func defaultDirectionSendsAndEmptyDescriptionIsSilent() {
        // Arrange
        let sdp = "v=0\nm=audio 9 RTP/AVP 0\nm=video 9 RTP/AVP 96\n"

        // Act
        let counts = [SendingMedia(sdp: sdp), SendingMedia(sdp: "")]

        // Assert
        #expect(counts == [SendingMedia(audio: 1, video: 1), .silent])
    }
}

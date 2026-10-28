@testable import FabricCallMedia
import FabricProtocol
import FabricVoIP
import ScreenCaptureKit
import Testing

/// Which incoming media is drawn and played (spec `voip_events.md` "Streams", lines 180-210; CR-W14-17 (1), (4)),
/// from remote descriptions written here and the peer's stream metadata.
@Suite struct RemoteRoutingTests {
    /// A remote offer: a camera stream with audio and video, a screen stream with audio and video, a third stream
    /// with video only, and a streamless video track.
    private static let fourStreams = RemoteSections(
        sdp: Self.sdp([
            Self.section("audio", mid: "0", msid: "cam"), Self.section("video", mid: "1", msid: "cam"),
            Self.section("audio", mid: "2", msid: "screen"), Self.section("video", mid: "3", msid: "screen"),
            Self.section("video", mid: "4", msid: "extra"), Self.section("video", mid: "5", msid: nil),
        ])
    ).sections

    /// The sections' mids, kinds, directions and streams are read from the description: a section's own direction,
    /// else the session's, port 0 never sends, and a missing `a=msid` or the stream `-` is streamless.
    @Test func sectionsReadMidKindDirectionAndStream() {
        // Arrange
        let sdp =
            "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\na=sendonly\r\na=msid-semantic: WMS cam\r\n"
            + "m=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:a\r\na=msid:cam track-a\r\n"
            + "m=video 9 UDP/TLS/RTP/SAVPF 96\r\na=mid:v\r\na=recvonly\r\na=msid:cam track-v\r\n"
            + "m=video 0 UDP/TLS/RTP/SAVPF 96\r\na=mid:z\r\na=msid:cam track-z\r\n"
            + "m=video 9 UDP/TLS/RTP/SAVPF 96\r\na=mid:dash\r\na=msid:- track-d\r\n"
            + "m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\na=mid:d\r\n"
            + "m=video 9 UDP/TLS/RTP/SAVPF 96\r\na=msid:cam no-mid\r\n"

        // Act
        let sections = RemoteSections(sdp: sdp).sections

        // Assert
        #expect(
            sections == [
                RemoteSection(mid: "a", kind: .audio, sending: .sends, stream: .stream(MediaStreamID("cam"))),
                RemoteSection(mid: "v", kind: .video, sending: .silent, stream: .stream(MediaStreamID("cam"))),
                RemoteSection(mid: "z", kind: .video, sending: .silent, stream: .stream(MediaStreamID("cam"))),
                RemoteSection(mid: "dash", kind: .video, sending: .sends, stream: .streamless),
                RemoteSection(mid: "d", kind: .other, sending: .sends, stream: .streamless),
            ])
    }

    /// Without metadata only the first incoming stream is used, as the camera: its audio plays and its video draws
    /// in the camera's view; every other stream's audio is silenced and its video draws nowhere.
    @Test func withoutMetadataOnlyTheFirstIncomingStreamIsUsed() {
        // Arrange
        let sections = Self.fourStreams

        // Act
        let routing = RemoteRouting(sections: sections, description: .notDescribed)

        // Assert
        #expect(
            routing.routes == [
                "0": .played, "1": .drawn(.userMedia), "2": .silenced, "3": .notDrawn, "4": .notDrawn, "5": .notDrawn,
            ])
        #expect(routing.media == RemoteMedia(userMedia: .present(audio: .playing, video: .drawn), screenShare: .absent))
    }

    /// A described `m.screenshare` stream draws in the screen's view and never in the camera's, while the
    /// `m.usermedia` stream draws as the camera; both play their audio.
    @Test func remoteScreenShareDrawsOnlyInItsOwnView() {
        // Arrange
        let description = RemoteStreamDescription.described([
            Self.stream("screen", .screenShare), Self.stream("cam", .userMedia),
        ])

        // Act
        let routing = RemoteRouting(sections: Self.fourStreams, description: description)

        // Assert
        #expect(
            routing.routes == [
                "0": .played, "1": .drawn(.userMedia), "2": .played, "3": .drawn(.screenShare), "4": .notDrawn,
                "5": .notDrawn,
            ])
        #expect(
            routing.media
                == RemoteMedia(userMedia: .present(audio: .playing, video: .drawn), screenShare: .present(audio: .playing, video: .drawn)))
    }

    /// A described peer's unlisted streams and streams of an unknown purpose are neither drawn nor played.
    @Test func unlistedAndUnknownPurposeStreamsAreNotUsed() {
        // Arrange
        let description = RemoteStreamDescription.described([
            Self.stream("cam", .unknown("org.example.hologram")), Self.stream("extra", .userMedia),
        ])

        // Act
        let routing = RemoteRouting(sections: Self.fourStreams, description: description)

        // Assert
        #expect(
            routing.routes == [
                "0": .silenced, "1": .notDrawn, "2": .silenced, "3": .notDrawn, "4": .drawn(.userMedia), "5": .notDrawn,
            ])
        #expect(routing.media == RemoteMedia(userMedia: .present(audio: .none, video: .drawn), screenShare: .absent))
    }

    /// A streamless track is ignored, also as the first incoming track of a peer without metadata: the first stream
    /// is the first that has one.
    @Test func streamlessTrackIsIgnored() {
        // Arrange
        let sections = RemoteSections(
            sdp: Self.sdp([Self.section("audio", mid: "0", msid: nil), Self.section("video", mid: "1", msid: "cam")])
        ).sections

        // Act
        let routing = RemoteRouting(sections: sections, description: .notDescribed)

        // Assert
        #expect(routing.routes == ["0": .silenced, "1": .drawn(.userMedia)])
        #expect(routing.media == RemoteMedia(userMedia: .present(audio: .none, video: .drawn), screenShare: .absent))
    }

    /// A stream whose `video_muted` is true is not drawn and reads as muted, and its audio still plays; a stream whose
    /// `audio_muted` is true still plays its audio (spec lines 188-197).
    @Test func videoMutedHidesTheVideoAndNoMuteSilencesAudio() {
        // Arrange
        let description = RemoteStreamDescription.described([
            DescribedStream(id: MediaStreamID("cam"), purpose: .userMedia, audio: .muted, video: .unmuted),
            DescribedStream(id: MediaStreamID("screen"), purpose: .screenShare, audio: .muted, video: .muted),
        ])

        // Act
        let routing = RemoteRouting(sections: Self.fourStreams, description: description)

        // Assert
        #expect(routing.routes["0"] == .played)
        #expect(routing.routes["1"] == .drawn(.userMedia))
        #expect(routing.routes["2"] == .played)
        #expect(routing.routes["3"] == .notDrawn)
        #expect(
            routing.media
                == RemoteMedia(userMedia: .present(audio: .playing, video: .drawn), screenShare: .present(audio: .playing, video: .muted)))
    }

    /// Two described streams of one purpose: both play their audio, and only the first one's video is drawn.
    @Test func secondStreamOfAPurposeIsHeardButNotDrawn() {
        // Arrange
        let description = RemoteStreamDescription.described([
            Self.stream("cam", .userMedia), Self.stream("screen", .userMedia),
        ])

        // Act
        let routing = RemoteRouting(sections: Self.fourStreams, description: description)

        // Assert
        #expect(routing.routes["0"] == .played)
        #expect(routing.routes["1"] == .drawn(.userMedia))
        #expect(routing.routes["2"] == .played)
        #expect(routing.routes["3"] == .notDrawn)
    }

    /// Only ScreenCaptureKit's user-declined error reads as screen recording being denied; any other error reads as
    /// the screen being unavailable (CR-W14-17 (1)).
    @Test func onlyTheUserDeclinedErrorReadsAsPermissionDenied() {
        // Arrange
        let declined = SCStreamError(.userDeclined)
        let others: [any Error] = [SCStreamError(.failedToStart), SCStreamError(.noCaptureSource), CancellationError()]

        // Act
        let declinedFailure = ScreenCaptureRefusal.failure(for: declined)
        let otherFailures = others.map(ScreenCaptureRefusal.failure(for:))

        // Assert
        #expect(declinedFailure == .permissionDenied(.screen))
        #expect(otherFailures == Array(repeating: .deviceUnavailable(.screen), count: 3))
    }

    /// A stream description with default mute states.
    private static func stream(_ id: String, _ purpose: StreamPurpose) -> DescribedStream {
        DescribedStream(id: MediaStreamID(id), purpose: purpose, audio: .unmuted, video: .unmuted)
    }

    /// A sending media section of `kind` with `mid` and, when given, the stream `msid`.
    private static func section(_ kind: String, mid: String, msid: String?) -> String {
        let label = msid.map { "a=msid:\($0) track-\(mid)\r\n" } ?? ""
        return "m=\(kind) 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\na=mid:\(mid)\r\na=sendrecv\r\n\(label)"
    }

    /// A description of `sections`.
    private static func sdp(_ sections: [String]) -> String {
        "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\n" + sections.joined()
    }
}

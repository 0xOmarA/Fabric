package import FabricProtocol

/// The WebRTC stream ID of a call stream (the first field of an SDP `a=msid` line), the key of its
/// `sdp_stream_metadata` entry (spec `voip_events.md` "Streams").
///
/// Stream IDs are opaque labels chosen by the sending client; Fabric compares them byte for byte and never
/// reads anything into them.
package struct MediaStreamID: Sendable, Hashable, CustomStringConvertible {
    /// The ID as sent.
    package let rawValue: String

    /// An ID.
    package init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    /// The ID; stream IDs carry no secret.
    package var description: String { rawValue }
}

/// What the one stream Fabric sends in a call is for (`sdp_stream_metadata` `purpose`).
///
/// Fabric only ever sends the two purposes the spec defines, so an unknown purpose, which `StreamPurpose` keeps
/// for incoming streams, cannot be built here.
package enum LocalStreamPurpose: Sendable, Hashable {
    /// `m.usermedia`: the microphone, and the camera or the synthetic picture that stands in for it.
    case userMedia
    /// `m.screenshare`: the stream of a call placed by sharing, holding the microphone's audio and the screen's
    /// video (CR-W14-17 (1)).
    case screenShare

    /// The wire purpose.
    package var wire: StreamPurpose {
        switch self {
        case .userMedia: .userMedia
        case .screenShare: .screenShare
        }
    }
}

/// Whether a stream carries a sending track of one kind.
package enum TrackPresence: Sendable, Hashable {
    /// A track is captured and sent.
    case sent
    /// No track of the kind is sent (receive-only audio, no video source).
    case absent
}

/// The one stream a call's capture plan sends, as the session machine describes it in `sdp_stream_metadata`
/// and the engine labels its tracks with (`a=msid`).
///
/// Fabric sends exactly one stream per call (CR-W14-17 (1)): a peer that does not describe its streams uses only
/// the first one it receives (spec "Streams"), and Fabric cannot know before the answer whether the peer
/// describes them. A call placed by sharing therefore sends one `m.screenshare` stream with the microphone's
/// audio and the screen's video and no camera, a recorded deviation from `sdp_stream_metadata.yaml`, which
/// defines `m.screenshare` as the screen-sharing tracks only.
package struct LocalStream: Sendable, Hashable {
    /// The stream ID of a user-media stream.
    package static let userMediaID = MediaStreamID("fabric-usermedia")
    /// The stream ID of the stream of a call placed by sharing; its own, never the user-media one.
    package static let screenShareID = MediaStreamID("fabric-screenshare")

    /// The stream ID.
    package let id: MediaStreamID
    /// What the stream is for.
    package let purpose: LocalStreamPurpose
    /// Whether it sends audio.
    package let audio: TrackPresence
    /// Whether it sends video.
    package let video: TrackPresence

    /// A stream.
    package init(id: MediaStreamID, purpose: LocalStreamPurpose, audio: TrackPresence, video: TrackPresence) {
        self.id = id
        self.purpose = purpose
        self.audio = audio
        self.video = video
    }

    /// The `sdp_stream_metadata` entry of the stream under `mute`: a track that is absent or muted reads as muted,
    /// and the video follows the screen's mute in a stream of a call placed by sharing, the camera's otherwise.
    package func described(_ mute: MuteSettings) -> DescribedStream {
        let videoMute: MuteState =
            switch purpose {
            case .userMedia: mute.camera
            case .screenShare: mute.screen
            }
        return DescribedStream(
            id: id, purpose: purpose.wire, audio: Self.state(audio, mute.microphone), video: Self.state(video, videoMute))
    }

    /// A track's mute state as described: muted when it is absent.
    private static func state(_ presence: TrackPresence, _ mute: MuteState) -> MuteState {
        switch presence {
        case .sent: mute
        case .absent: .muted
        }
    }
}

/// The stream a capture plan sends.
extension CapturePlan {
    /// The stream this plan sends: `m.screenshare` with its own ID for a screen, `m.usermedia` otherwise.
    package var stream: LocalStream {
        let audio: TrackPresence =
            switch self.audio {
            case .microphone: .sent
            case .receiveOnly: .absent
            }
        switch video {
        case .screen:
            return LocalStream(id: LocalStream.screenShareID, purpose: .screenShare, audio: audio, video: .sent)
        case .camera, .synthetic:
            return LocalStream(id: LocalStream.userMediaID, purpose: .userMedia, audio: audio, video: .sent)
        case .none:
            return LocalStream(id: LocalStream.userMediaID, purpose: .userMedia, audio: audio, video: .absent)
        }
    }
}

/// One entry of `sdp_stream_metadata`, sent or received: the stream, its purpose and its mute states.
///
/// The purpose keeps unknown values (`StreamPurpose.unknown`), so a received stream of an unknown purpose is
/// ignored by rule rather than lost in decoding; `audio_muted` and `video_muted` default to false (the schema's
/// defaults), which reads as `unmuted`.
package struct DescribedStream: Sendable, Hashable {
    /// The stream ID.
    package let id: MediaStreamID
    /// What the stream is for.
    package let purpose: StreamPurpose
    /// `audio_muted`.
    package let audio: MuteState
    /// `video_muted`.
    package let video: MuteState

    /// A description.
    package init(id: MediaStreamID, purpose: StreamPurpose, audio: MuteState, video: MuteState) {
        self.id = id
        self.purpose = purpose
        self.audio = audio
        self.video = video
    }

    /// The description of a decoded metadata entry.
    init(_ entry: StreamDescription) {
        self.init(
            id: MediaStreamID(entry.streamId), purpose: entry.purpose, audio: entry.audioMuted == true ? .muted : .unmuted,
            video: entry.videoMuted == true ? .muted : .unmuted)
    }

    /// The metadata entry to send.
    var entry: StreamDescription {
        StreamDescription(streamId: id.rawValue, purpose: purpose, audioMuted: audio == .muted, videoMuted: video == .muted)
    }
}

/// Whether the other side describes its streams, and how (spec "Streams", lines 199-210).
///
/// `notDescribed` is the compatibility rule: `sdp_stream_metadata` absent from the peer's initial invite or its
/// selected answer means only the first incoming stream is used, for the whole call. `described` lists the
/// streams the peer labelled, in its order; an incoming stream not listed, or listed with an unknown purpose, is
/// ignored.
package enum RemoteStreamDescription: Sendable, Hashable {
    /// No `sdp_stream_metadata`: one stream.
    case notDescribed
    /// The peer's `sdp_stream_metadata`.
    case described([DescribedStream])

    /// The description of an event's optional `sdp_stream_metadata`.
    init(_ metadata: StreamMetadata?) {
        guard let metadata else {
            self = .notDescribed
            return
        }
        self = .described(metadata.streams.map(DescribedStream.init))
    }

    /// How the peer placed the call this description belongs to: by sharing when it lists an `m.screenshare`
    /// stream and no `m.usermedia` stream (CR-W14-17 (5)), with user media otherwise.
    package var placement: CallPlacement {
        guard case .described(let streams) = self else {
            return .userMedia
        }
        let purposes = Set(streams.map(\.purpose))
        return purposes.contains(.screenShare) && !purposes.contains(.userMedia) ? .bySharing : .userMedia
    }
}

/// How a call was placed, as its invite describes it.
package enum CallPlacement: Sendable, Hashable {
    /// With the microphone, and the camera for a video call.
    case userMedia
    /// By sharing a screen: its one described stream is `m.screenshare`. It is answered with one `m.usermedia`
    /// stream holding the microphone and no camera (CR-W14-17 (5)).
    case bySharing
}

/// Stream lists as event content writes them.
extension [DescribedStream] {
    /// The `sdp_stream_metadata` object of these streams.
    var metadata: StreamMetadata {
        StreamMetadata(streams: map(\.entry))
    }
}

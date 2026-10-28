internal import FabricProtocol
package import FabricVoIP

/// Which incoming media is drawn and played, from the remote description's sections and the peer's
/// `sdp_stream_metadata` (spec `voip_events.md` "Streams", lines 180-210; ES 1.6.6).
///
/// The rules, applied to the sections the peer sends in:
/// - A streamless track is ignored.
/// - A peer that does not describe its streams gives only its first incoming stream (the stream of the first
///   sending section with a stream), read as `m.usermedia`; every other stream is ignored.
/// - A peer that describes its streams gives the streams it lists with purpose `m.usermedia` or `m.screenshare`;
///   unlisted streams and streams of an unknown purpose are ignored.
/// - The audio of every stream given is played, whatever its `audio_muted` or `video_muted` says (lines 188-194,
///   CR-W14-17 (1)).
/// - The video of the first stream given of each purpose is drawn in that purpose's view, so a shared screen never
///   draws as the camera; it is not drawn while that stream's `video_muted` is true (lines 196-197). Other video
///   is not drawn.
///
/// An ignored audio track is disabled and an undrawn video track feeds no renderer.
///
/// ```swift
/// let routing = RemoteRouting(sections: RemoteSections(sdp: sdp).sections, description: .notDescribed)
/// let route = routing.routes["1"]
/// ```
struct RemoteRouting: Sendable, Equatable {
    /// The route of each section, by `a=mid`.
    let routes: [String: RemoteRoute]
    /// The summary the session machine and the call window read.
    let media: RemoteMedia

    /// The routing of `sections` under `description`.
    init(sections: [RemoteSection], description: RemoteStreamDescription) {
        let sending = sections.filter { $0.sending == .sends && $0.kind != .other }
        let given = Self.given(sending, description)
        var routes: [String: RemoteRoute] = [:]
        var drawnStream: [RemoteVideoPurpose: MediaStreamID] = [:]
        for section in sections {
            routes[section.mid] = Self.route(section, given: given, drawn: &drawnStream)
        }
        self.routes = routes
        media = RemoteMedia(
            userMedia: Self.summary(of: .userMedia, sending, given, drawn: drawnStream[.userMedia]),
            screenShare: Self.summary(of: .screenShare, sending, given, drawn: drawnStream[.screenShare]))
    }

    /// The streams whose media is used, with their purpose and video mute.
    private static func given(_ sending: [RemoteSection], _ description: RemoteStreamDescription) -> [MediaStreamID: GivenStream] {
        switch description {
        case .notDescribed:
            let first = sending.lazy.compactMap { section -> MediaStreamID? in
                guard case .stream(let id) = section.stream else {
                    return nil
                }
                return id
            }.first
            return first.map { [$0: GivenStream(purpose: .userMedia, video: .unmuted)] } ?? [:]
        case .described(let streams):
            var given: [MediaStreamID: GivenStream] = [:]
            for stream in streams where given[stream.id] == nil {
                switch stream.purpose {
                case .userMedia: given[stream.id] = GivenStream(purpose: .userMedia, video: stream.video)
                case .screenShare: given[stream.id] = GivenStream(purpose: .screenShare, video: stream.video)
                case .unknown: continue
                }
            }
            return given
        }
    }

    /// The route of one section; `drawn` records the stream already drawn in each view.
    private static func route(
        _ section: RemoteSection, given: [MediaStreamID: GivenStream], drawn: inout [RemoteVideoPurpose: MediaStreamID]
    ) -> RemoteRoute {
        guard section.sending == .sends, case .stream(let id) = section.stream, let stream = given[id] else {
            return section.kind == .audio ? .silenced : .notDrawn
        }
        switch section.kind {
        case .audio:
            return .played
        case .other:
            return .notDrawn
        case .video:
            guard stream.video == .unmuted, drawn[stream.purpose].map({ $0 == id }) ?? true else {
                return .notDrawn
            }
            drawn[stream.purpose] = id
            return .drawn(stream.purpose)
        }
    }

    /// What the stream of `purpose` brings: the one whose video is drawn, else the first given one.
    private static func summary(
        of purpose: RemoteVideoPurpose, _ sending: [RemoteSection], _ given: [MediaStreamID: GivenStream],
        drawn: MediaStreamID?
    ) -> RemoteStreamMedia {
        let first = sending.lazy.compactMap { section -> MediaStreamID? in
            guard case .stream(let id) = section.stream, given[id]?.purpose == purpose else {
                return nil
            }
            return id
        }.first
        guard let id = drawn ?? first, let stream = given[id] else {
            return .absent
        }
        let own = sending.filter { $0.stream == .stream(id) }
        let audio: RemoteAudio = own.contains { $0.kind == .audio } ? .playing : .none
        let video: RemoteVideo =
            if drawn == id {
                .drawn
            } else if own.contains(where: { $0.kind == .video }), stream.video == .muted {
                .muted
            } else {
                .none
            }
        return .present(audio: audio, video: video)
    }
}

/// What one section's track does.
enum RemoteRoute: Sendable, Equatable {
    /// An audio track that plays.
    case played
    /// An audio track that is disabled.
    case silenced
    /// A video track drawn in this purpose's view.
    case drawn(RemoteVideoPurpose)
    /// A video track that feeds no renderer.
    case notDrawn
}

/// The view a remote video track is drawn in.
package enum RemoteVideoPurpose: Sendable, Hashable {
    /// The peer's camera (`m.usermedia`, or the one stream of a peer that does not describe its streams).
    case userMedia
    /// The peer's shared screen (`m.screenshare`).
    case screenShare
}

/// A stream whose media is used.
private struct GivenStream: Sendable, Equatable {
    /// Its view.
    let purpose: RemoteVideoPurpose
    /// Its `video_muted`.
    let video: MuteState
}

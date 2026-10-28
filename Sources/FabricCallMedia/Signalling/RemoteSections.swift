internal import FabricVoIP
internal import Foundation

/// The media sections of the remote description as stream routing reads them: each section's `a=mid`, kind,
/// whether it sends, and the stream its track belongs to (the first `a=msid` line's stream ID, RFC 8830).
///
/// The engine reads the applied remote description rather than WebRTC's receiver streams so the rules of
/// `RemoteRouting` are plain functions of text and metadata. A section without `a=mid` cannot be matched to a
/// transceiver and is left out. A section whose track has no stream (no `a=msid`, or the stream ID `-`) is
/// streamless, which the spec says to ignore (`voip_events.md` line 210). Directions follow `SendingMedia`: the
/// section's attribute, else the session-level one, else `sendrecv`, and port 0 never sends.
///
/// ```swift
/// let sections = RemoteSections(sdp: peerConnection.remoteDescription?.sdp ?? "").sections
/// ```
struct RemoteSections: Sendable, Equatable {
    /// The sections in description order.
    let sections: [RemoteSection]

    /// The sections of `sdp`.
    init(sdp: String) {
        let lines = sdp.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let sessionSending = Self.sending(in: lines.prefix { !$0.hasPrefix("m=") }) ?? .sends
        var sections: [RemoteSection] = []
        var index = lines.startIndex
        while let start = lines[index...].firstIndex(where: { $0.hasPrefix("m=") }) {
            let end = lines[(start + 1)...].firstIndex { $0.hasPrefix("m=") } ?? lines.endIndex
            let body = lines[(start + 1)..<end]
            let fields = lines[start].dropFirst(2).split(separator: " ")
            let kind: SectionKind =
                switch fields.first {
                case "audio": .audio
                case "video": .video
                default: .other
                }
            let open = fields.count > 1 && fields[1] != "0"
            let sending = open ? (Self.sending(in: body) ?? sessionSending) : .silent
            if let mid = body.first(where: { $0.hasPrefix("a=mid:") }).map({ String($0.dropFirst("a=mid:".count)) }) {
                sections.append(RemoteSection(mid: mid, kind: kind, sending: sending, stream: Self.stream(in: body)))
            }
            index = end
        }
        self.sections = sections
    }

    /// The stream of a section's track: the stream ID of its first `a=msid` line, streamless for none or `-`.
    private static func stream(in lines: some Sequence<String>) -> SectionStream {
        guard let line = lines.first(where: { $0.hasPrefix("a=msid:") }),
            let id = line.dropFirst("a=msid:".count).split(separator: " ").first, id != "-"
        else {
            return .streamless
        }
        return .stream(MediaStreamID(String(id)))
    }

    /// The last direction attribute among `lines`.
    private static func sending(in lines: some Sequence<String>) -> SectionSending? {
        lines.reduce(nil) { found, line in
            switch line {
            case "a=sendrecv", "a=sendonly": .sends
            case "a=recvonly", "a=inactive": .silent
            default: found
            }
        }
    }
}

/// One media section of the remote description.
struct RemoteSection: Sendable, Equatable {
    /// Its `a=mid`, which names its transceiver.
    let mid: String
    /// Audio, video or another kind.
    let kind: SectionKind
    /// Whether the peer sends media in it.
    let sending: SectionSending
    /// The stream its track belongs to.
    let stream: SectionStream
}

/// The kind of a media section.
enum SectionKind: Sendable, Equatable {
    /// `m=audio`.
    case audio
    /// `m=video`.
    case video
    /// Anything else (data channels), which calls do not route.
    case other
}

/// Whether the peer sends in a section.
enum SectionSending: Sendable, Equatable {
    /// `sendrecv` or `sendonly` with a port.
    case sends
    /// `recvonly`, `inactive` or port 0.
    case silent
}

/// The stream a section's track belongs to.
enum SectionStream: Sendable, Equatable {
    /// The stream with this ID.
    case stream(MediaStreamID)
    /// No stream: the track is ignored.
    case streamless
}

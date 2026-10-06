internal import Foundation

/// How many audio and video sections of one session description send media.
///
/// The engine reads WebRTC's applied descriptions (`localDescription`, `remoteDescription`) rather than the
/// transceivers' negotiated direction, which WebRTC exposes only through an out-pointer (`currentDirection:`) and
/// so only through `unsafe`. A section sends when its port is not 0 and its direction attribute, or the
/// session-level one, or the default `sendrecv`, is `sendrecv` or `sendonly` (RFC 8866 6.7). The remote
/// description's count is what `CallMediaEvent.remoteStreams` reports; the local one decides whether the power
/// activity also keeps the display awake.
///
/// ```swift
/// let remote = SendingMedia(sdp: peerConnection.remoteDescription?.sdp ?? "")
/// ```
struct SendingMedia: Sendable, Equatable {
    /// Sending audio sections.
    let audio: Int
    /// Sending video sections.
    let video: Int

    /// Nothing sends.
    static let silent = SendingMedia(audio: 0, video: 0)

    /// The counts of an explicit tally.
    init(audio: Int, video: Int) {
        self.audio = audio
        self.video = video
    }

    /// Counts the sending sections of `sdp`.
    init(sdp: String) {
        let lines = sdp.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let sessionDirection = Self.direction(in: lines.prefix { !$0.hasPrefix("m=") }) ?? .sends
        var audio = 0
        var video = 0
        var index = lines.startIndex
        while let start = lines[index...].firstIndex(where: { $0.hasPrefix("m=") }) {
            let end = lines[(start + 1)...].firstIndex { $0.hasPrefix("m=") } ?? lines.endIndex
            let fields = lines[start].dropFirst(2).split(separator: " ")
            let direction = Self.direction(in: lines[(start + 1)..<end]) ?? sessionDirection
            if fields.count > 1, fields[1] != "0", direction == .sends {
                switch fields[0] {
                case "audio": audio += 1
                case "video": video += 1
                default: break
                }
            }
            index = end
        }
        self.init(audio: audio, video: video)
    }

    /// The last direction attribute among `lines`.
    private static func direction(in lines: some Sequence<String>) -> SectionDirection? {
        lines.reduce(nil) { found, line in
            switch line {
            case "a=sendrecv", "a=sendonly": .sends
            case "a=recvonly", "a=inactive": .silent
            default: found
            }
        }
    }
}

/// Whether a section's direction sends.
private enum SectionDirection {
    /// `sendrecv` or `sendonly`.
    case sends
    /// `recvonly` or `inactive`.
    case silent
}

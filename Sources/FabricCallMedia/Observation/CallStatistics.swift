internal import FabricVoIP
internal import Foundation
internal import WebRTC

/// The RTP counters of one media session, read from WebRTC's standard statistics (`inbound-rtp`,
/// `outbound-rtp`; ES 1.6.6).
///
/// The call tests read them to prove media flows: aiortc's 440 Hz tone arrives with an audio level above zero,
/// and video packets and decoded frames grow on the receiving side (ES E7, 4.1). Counters of several streams of
/// one kind are summed; a kind with no stream reads zero packets and an unreported level.
package struct CallStatistics: Sendable, Equatable {
    /// Received audio.
    package let audioIn: InboundAudio
    /// Received video.
    package let videoIn: InboundVideo
    /// Sent audio packets.
    package let audioPacketsSent: UInt64
    /// Sent video.
    package let videoOut: OutboundVideo
    /// The `candidateType` of the remote candidate of each transport's selected candidate pair (`host`, `srflx`,
    /// `relay`, or `prflx` for an address WebRTC learnt only from the peer's connectivity checks, never from a candidate
    /// the peer signalled), in transport order; empty before a pair is selected.
    package let selectedRemoteCandidateTypes: [String]

    /// The counters of a WebRTC statistics report.
    init(_ report: RTCStatisticsReport) {
        let entries = Array(report.statistics.values)
        let inbound = entries.filter { $0.type == "inbound-rtp" }
        let outbound = entries.filter { $0.type == "outbound-rtp" }
        let audioIn = inbound.filter { $0.kind == "audio" }
        let videoIn = inbound.filter { $0.kind == "video" }
        let levels = audioIn.compactMap { $0.number("audioLevel")?.doubleValue }
        self.audioIn = InboundAudio(
            packetsReceived: audioIn.sum("packetsReceived"),
            level: levels.max().map(AudioLevel.reported) ?? .notReported)
        self.videoIn = InboundVideo(
            packetsReceived: videoIn.sum("packetsReceived"), framesDecoded: videoIn.sum("framesDecoded"))
        audioPacketsSent = outbound.filter { $0.kind == "audio" }.sum("packetsSent")
        let videoOut = outbound.filter { $0.kind == "video" }
        self.videoOut = OutboundVideo(packetsSent: videoOut.sum("packetsSent"), framesEncoded: videoOut.sum("framesEncoded"))
        let byId = report.statistics
        selectedRemoteCandidateTypes = entries.filter { $0.type == "transport" }.sorted { $0.id < $1.id }.compactMap { transport in
            guard let pairId = transport.values["selectedCandidatePairId"] as? String, let pair = byId[pairId],
                let remoteId = pair.values["remoteCandidateId"] as? String, let remote = byId[remoteId]
            else {
                return nil
            }
            return remote.values["candidateType"] as? String
        }
    }
}

/// Received audio counters.
package struct InboundAudio: Sendable, Equatable {
    /// RTP packets received.
    package let packetsReceived: UInt64
    /// The latest audio level of the loudest stream.
    package let level: AudioLevel
}

/// Received video counters.
package struct InboundVideo: Sendable, Equatable {
    /// RTP packets received.
    package let packetsReceived: UInt64
    /// Frames decoded.
    package let framesDecoded: UInt64
}

/// Sent video counters.
package struct OutboundVideo: Sendable, Equatable {
    /// RTP packets sent.
    package let packetsSent: UInt64
    /// Frames encoded.
    package let framesEncoded: UInt64
}

/// An audio level from WebRTC statistics.
package enum AudioLevel: Sendable, Equatable {
    /// WebRTC reported this level, from 0 (silence) to 1 (full scale).
    case reported(Double)
    /// No audio stream reported a level.
    case notReported
}

/// The coarse quality indicator of the call window, from one statistics report (ES 1.6.6).
///
/// The loss ratio over everything received so far and the worst inbound jitter decide it: under 2 % loss and
/// 30 ms jitter is good, under 10 % and 100 ms degraded, anything worse, or nothing received at all, poor.
enum QualityEstimate {
    /// The quality a report shows.
    static func quality(of report: RTCStatisticsReport) -> CallQuality {
        let inbound = report.statistics.values.filter { $0.type == "inbound-rtp" }
        let received = inbound.reduce(0.0) { $0 + ($1.number("packetsReceived")?.doubleValue ?? 0) }
        let lost = inbound.reduce(0.0) { $0 + max(0, $1.number("packetsLost")?.doubleValue ?? 0) }
        let jitter = inbound.compactMap { $0.number("jitter")?.doubleValue }.max() ?? 0
        guard received > 0 else {
            return .poor
        }
        let loss = lost / (lost + received)
        if loss < 0.02, jitter < 0.03 {
            return .good
        }
        if loss < 0.10, jitter < 0.10 {
            return .degraded
        }
        return .poor
    }
}

/// Reading members of one statistics entry.
extension RTCStatistics {
    /// The `kind` member (`audio` or `video`).
    fileprivate var kind: String? {
        values["kind"] as? String
    }

    /// A numeric member.
    fileprivate func number(_ key: String) -> NSNumber? {
        values[key] as? NSNumber
    }
}

/// Summing a counter over entries.
extension [RTCStatistics] {
    /// The sum of a non-negative counter over the entries, saturating rather than overflowing.
    fileprivate func sum(_ key: String) -> UInt64 {
        reduce(UInt64(0)) { total, entry in
            let (value, overflow) = total.addingReportingOverflow(entry.number(key)?.uint64Value ?? 0)
            return overflow ? .max : value
        }
    }
}

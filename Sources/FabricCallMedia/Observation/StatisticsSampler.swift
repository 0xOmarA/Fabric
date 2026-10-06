internal import Foundation
internal import WebRTC

/// The call window's quality samples: `statistics()` every 2 s, only while the window is visible (ES 1.6.6).
///
/// A main-queue timer asks the peer connection for a report; WebRTC answers on its own thread, where the report
/// is reduced to a `CallQuality` and delivered to the engine's domain like a delegate event. Hidden or ended, the
/// timer is cancelled, so an occluded call window costs no statistics work.
@MainActor
final class StatisticsSampler {
    /// The interval between samples.
    static let interval = DispatchTimeInterval.seconds(2)

    /// The timer while sampling.
    private var timer: SamplerState = .paused

    /// A sampler that is paused.
    init() {}

    /// Starts sampling `peerConnection`, delivering each quality through `deliver`; already sampling is a no-op.
    func resume(_ peerConnection: RTCPeerConnection, deliver: @escaping @Sendable (BridgeEvent) -> Void) {
        guard case .paused = timer else {
            return
        }
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now() + Self.interval, repeating: Self.interval)
        source.setEventHandler { [weak peerConnection] in
            peerConnection?.statistics { report in
                deliver(.stats(QualityEstimate.quality(of: report)))
            }
        }
        source.resume()
        timer = .sampling(source)
    }

    /// Stops sampling.
    func pause() {
        guard case .sampling(let source) = timer else {
            return
        }
        source.cancel()
        timer = .paused
    }
}

/// Whether the call window wants quality samples.
package enum StatisticsSampling: Sendable, Hashable {
    /// The call window is visible: sample every 2 s.
    case whileVisible
    /// The call window is hidden or closed: no sampling.
    case paused
}

/// The sampling timer, while sampling.
private enum SamplerState {
    /// No timer.
    case paused
    /// The running timer.
    case sampling(any DispatchSourceTimer)
}

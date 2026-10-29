internal import FabricCore
internal import FabricVoIP
internal import WebRTC

/// The call window's quality samples: `statistics()` every 2 s, only while the window is visible (ES 1.6.6).
///
/// A tick loop on the engine's injected clock asks the peer connection for a report at 2 s, 4 s, 6 s… after sampling
/// resumed, skipping the points a late sample missed, so a window left open across a machine sleep takes one sample on
/// wake rather than one for every 2 s slept. WebRTC answers on its own thread, where the report is reduced to a
/// `CallQuality`, which the loop delivers to the engine's domain like a delegate event. The answer is an `ExternalWait`
/// (backbone 3.7): the loop waits on WebRTC, not on a tracked task. Hidden or ended, the loop is cancelled, and a
/// sample whose answer comes after that is dropped, so an occluded call window costs no statistics work and receives
/// no sample. The loop is a tracked root of the time source's activity owned by the sampler, the engine's part that
/// starts and cancels it (BB 6.4), so a test on a manual clock advances exactly 2 s and sees exactly one sample.
@MainActor
final class StatisticsSampler {
    /// The interval between samples.
    static let interval = Duration.seconds(2)

    /// The clock the samples are timed on and the activity the loop is counted in.
    private let time: TimeSource
    /// The loop while sampling.
    private var loop: SamplerState = .paused
    /// The peer connection sampled; the session owns it.
    private weak var peerConnection: RTCPeerConnection?

    /// A sampler on `time` that is paused.
    init(time: TimeSource) {
        self.time = time
    }

    /// Starts sampling `peerConnection`, delivering each quality through `deliver`; already sampling is a no-op.
    func resume(_ peerConnection: RTCPeerConnection, deliver: @escaping @Sendable (BridgeEvent) -> Void) {
        guard case .paused = loop else {
            return
        }
        self.peerConnection = peerConnection
        let clock = OpenedClock.continuous(of: time)
        let task = time.activity.root("callMedia.statistics") { [self] in
            await self.sample(every: Self.interval, on: clock, deliver: deliver)
        }
        loop = .sampling(task)
    }

    /// Samples at `interval`, `2 × interval`, … on `clock` until the loop is cancelled (`pause()`, which the session's
    /// release calls) or the peer connection is gone. A sample taken late (a stall, a machine sleep the continuous clock
    /// counted, a slow report) is followed by the next grid point after the clock's reading, never by the samples it
    /// missed (`TickGrid`).
    private func sample(every interval: Duration, on clock: OpenedClock, deliver: @Sendable (BridgeEvent) -> Void) async {
        let grid = TickGrid(interval: interval)
        var next = clock.now.advanced(by: interval)
        while true {
            do {
                try await clock.sleep(until: next)
            } catch {
                return
            }
            guard let quality = await sample(), !Task.isCancelled else {
                return
            }
            deliver(.stats(quality))
            next = grid.deadline(after: next, now: clock.now)
        }
    }

    /// Stops sampling.
    func pause() {
        guard case .sampling(let task) = loop else {
            return
        }
        task.cancel()
        loop = .paused
    }

    /// One report of the peer connection, reduced on WebRTC's thread where it arrives; `nil` once the connection is
    /// gone.
    private func sample() async -> CallQuality? {
        guard let peerConnection else {
            return nil
        }
        return await ExternalWait.wait(on: "callMedia.statistics") { (resumer: TrackedResumer<CallQuality, Never>) in
            peerConnection.statistics { report in
                resumer.resume(returning: QualityEstimate.quality(of: report))
            }
        }
    }
}

/// Whether the call window wants quality samples.
package enum StatisticsSampling: Sendable, Hashable {
    /// The call window is visible: sample every 2 s.
    case whileVisible
    /// The call window is hidden or closed: no sampling.
    case paused
}

/// The sampling loop, while sampling.
private enum SamplerState {
    /// No loop.
    case paused
    /// The running loop.
    case sampling(Task<Void, Never>)
}

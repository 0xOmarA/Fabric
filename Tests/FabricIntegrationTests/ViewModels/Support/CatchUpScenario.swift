import FabricPresentation
import FabricTestHarness

/// A frame scheduler paced like a 60 Hz display link: a frame runs at most every 16.7 ms, and only while some client
/// asked for one, as `FrameScheduler` behaves.
@MainActor
final class PacedFrames: FrameScheduling {
    /// The display's frame interval.
    static let interval = Duration.nanoseconds(16_666_667)

    /// The clients that asked for the next frame.
    private var pending: [any FrameClient] = []
    /// The number of the last frame.
    private var number: UInt64 = 0

    /// A scheduler with no requests.
    init() {}

    /// Records the request once per frame.
    func requestFrame(for client: any FrameClient) {
        guard !pending.contains(where: { $0 === client }) else {
            return
        }
        pending.append(client)
    }

    /// Runs frames on the display's cadence until `done` holds, failing with `HarnessFailure.timedOut` naming `what`
    /// once `timeout` has passed or the task is cancelled.
    func drive(_ what: String, timeout: Duration, until done: () -> Bool) async throws(HarnessFailure) {
        _ = try await drive(what, timeout: timeout, recording: { 0 }, until: done)
    }

    /// Runs frames on the display's cadence until `done` holds; returns, for each frame run, how much `counter` grew.
    ///
    /// The loop runs on the main actor, so it ends at its deadline and at the first cancellation (a test's time limit
    /// cancels the test): a loop that went on with every sleep failing at once would hold the main actor for the rest
    /// of the process, and every test waiting for it, and every server slot those tests hold, would wait with it.
    func drive(_ what: String, timeout: Duration, recording counter: () -> Int, until done: () -> Bool) async throws(HarnessFailure) -> [Int] {
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: timeout)
        var deadline = clock.now
        var growth: [Int] = []
        while !done() {
            guard clock.now < end else {
                throw .timedOut(what: what)
            }
            deadline = deadline.advanced(by: Self.interval)
            do {
                try await clock.sleep(until: deadline)
            } catch {
                /* sleep only throws CancellationError */
                throw .timedOut(what: "\(what) (cancelled)")
            }
            guard !pending.isEmpty else {
                continue
            }
            let before = counter()
            number += 1
            let clients = pending
            pending.removeAll()
            for client in clients {
                client.frame(FrameTick(number: number))
            }
            growth.append(counter() - before)
        }
        return growth
    }
}

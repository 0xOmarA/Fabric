import FabricPresentation

/// A frame scheduler the test drives by hand: clients ask for frames, `tick()` runs one frame for every client
/// that asked, and `nextRequest()` suspends until some client asks.
///
/// It stands in for FabricUI's display-link scheduler, so tests count frames instead of timing them, and wait on
/// the request a finished job makes rather than on a clock.
@MainActor
final class TestFrames: FrameScheduling {
    /// The clients that asked for the next frame, in order.
    private var pending: [any FrameClient] = []
    /// The number of the last frame run.
    private(set) var frameNumber: UInt64 = 0
    /// Tests waiting for a request.
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// A scheduler with no requests.
    init() {}

    /// Whether some client waits for a frame.
    var hasRequests: Bool {
        !pending.isEmpty
    }

    /// Records the request of `client` once per frame and wakes waiting tests.
    func requestFrame(for client: any FrameClient) {
        guard !pending.contains(where: { $0 === client }) else {
            return
        }
        pending.append(client)
        let waiting = waiters
        waiters.removeAll()
        for waiter in waiting {
            waiter.resume()
        }
    }

    /// Runs one frame for every client that asked; returns how many ran.
    @discardableResult
    func tick() -> Int {
        frameNumber += 1
        let clients = pending
        pending.removeAll()
        for client in clients {
            client.frame(FrameTick(number: frameNumber))
        }
        return clients.count
    }

    /// Suspends until some client asks for a frame (at once when one already has) or the test is cancelled. A client
    /// that never asks leaves the test parked for the runner's no-progress watchdog, which names it.
    func nextRequest() async {
        guard pending.isEmpty, !Task.isCancelled else {
            return
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiters.append($0) }
        } onCancel: {
            Task { @MainActor in self.wakeAll() }
        }
    }

    /// Runs frames as clients ask for them until `done` holds after a frame, or the test is cancelled.
    func run(until done: () -> Bool) async {
        while !done(), !Task.isCancelled {
            await nextRequest()
            tick()
        }
    }

    /// Wakes every waiting test.
    private func wakeAll() {
        let waiting = waiters
        waiters.removeAll()
        for waiter in waiting {
            waiter.resume()
        }
    }
}

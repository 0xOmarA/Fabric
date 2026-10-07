import FabricPresentation
import FabricUI

/// A frame source the test drives by hand, standing in for the display link: the scheduler resumes it when a client
/// asks for a frame and pauses it when none waits, and the test runs one refresh at a time.
///
/// Tests therefore count frames instead of timing them, and wait on the scheduler's own resume signal (a real
/// request) rather than on a clock.
@MainActor
final class HandFrameSource: FrameSource {
    /// The scheduler's refresh handler.
    private var handler: (@MainActor () -> Void)?
    /// Whether the scheduler wants refreshes.
    private(set) var running = false
    /// Tests waiting for the source to be resumed.
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// A paused source.
    init() {}

    /// Keeps the scheduler's handler.
    func connect(_ handler: @escaping @MainActor () -> Void) {
        self.handler = handler
    }

    /// The scheduler wants refreshes: wakes waiting tests.
    func resume() {
        running = true
        let waiting = waiters
        waiters.removeAll()
        for waiter in waiting {
            waiter.resume()
        }
    }

    /// The scheduler wants no refresh.
    func pause() {
        running = false
    }

    /// One refresh.
    func refresh() {
        handler?()
    }

    /// Suspends until the scheduler wants a refresh (at once when it does) or the test's time limit cancels it.
    func untilRunning() async {
        guard !running, !Task.isCancelled else {
            return
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiters.append($0) }
        } onCancel: {
            Task { @MainActor in self.wakeAll() }
        }
    }

    /// Runs refreshes as the scheduler asks for them until `done` holds after one, or the test is cancelled.
    func run(until done: () -> Bool) async {
        while !done(), !Task.isCancelled {
            await untilRunning()
            refresh()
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

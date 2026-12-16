import FabricPresentation

/// A test drives the same frame queue as the models. No timer or polling is needed.
@MainActor
final class IntegrationFrames: FrameScheduling {
    /// The clients that asked for the next frame.
    private var pending: [any FrameClient] = []
    /// The number of the last frame.
    private var number: UInt64 = 0
    /// The test waiting for a request.
    private var waiter: CheckedContinuation<Void, Never>?

    /// All frame requests have been served.
    var isIdle: Bool { pending.isEmpty }

    /// Records the request once per frame and wakes the waiting test.
    func requestFrame(for client: any FrameClient) {
        guard !pending.contains(where: { $0 === client }) else {
            return
        }
        pending.append(client)
        wake()
    }

    /// Recheck the condition after each frame, including when a client requests another one.
    func run(until done: () -> Bool) async {
        while !done(), !Task.isCancelled {
            await nextRequest()
            runFrame()
        }
    }

    /// Drain requests made by clients during a frame as well.
    func runPending() {
        while !isIdle {
            runFrame()
        }
    }

    /// Clients requesting another turn do not join the current frame.
    private func runFrame() {
        number += 1
        let clients = pending
        pending.removeAll()
        for client in clients {
            client.frame(FrameTick(number: number))
        }
    }

    /// Returns once a client asks for a frame, or the test is cancelled.
    func nextRequest() async {
        guard pending.isEmpty else {
            return
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiter = $0 }
        } onCancel: {
            Task { @MainActor in self.wake() }
        }
    }

    /// Wakes the waiting test.
    private func wake() {
        waiter?.resume()
        waiter = nil
    }
}

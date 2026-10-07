package import FabricPresentation

/// The window's frame scheduler (ES 1.8.3, PERF-05): view models, view controllers and the attention publisher ask
/// it for a frame, and it runs each of them once at the next display refresh.
///
/// The display link runs only while some client waits: the first request resumes the source, and a refresh that
/// finds nothing pending pauses it, so an idle window has no running display link. A frame runs its clients in
/// passes: a client asked for by another client during the frame (a view controller whose model just applied a
/// diff) runs in a later pass of the same frame, so a model's application and the table's update land on the same
/// display refresh. At most `passesPerFrame` passes run; anything asked for after that waits for the next refresh,
/// so a client that keeps asking can never stall the main thread.
///
/// ```swift
/// let scheduler = FrameScheduler(source: DisplayLinkFrameSource(view: window.contentView))
/// let list = RoomListModel(account: key, reader: pool, feed: feed, scheduler: scheduler, freshness: board)
/// ```
package final class FrameScheduler: FrameScheduling {
    /// The most passes one display refresh runs.
    package static let passesPerFrame = 3

    /// Where refreshes come from.
    private let source: any FrameSource
    /// The clients waiting for the next frame, in request order.
    private var pending: [any FrameClient] = []
    /// The number of the last frame that ran clients.
    private var lastFrame: UInt64 = 0
    /// Whether the source is delivering refreshes.
    private var sourceState = FrameSourceState.paused
    /// Counts for tests and diagnostics.
    package private(set) var statistics = FrameSchedulerStatistics()

    /// A scheduler driven by `source`; the source stays paused until the first request.
    package init(source: any FrameSource) {
        self.source = source
        source.connect { [weak self] in
            self?.runFrame()
        }
    }

    /// Whether the source delivers refreshes now (tests check an idle window has none running).
    package var state: FrameSourceState {
        sourceState
    }

    /// Records `client` for the next frame, once, and resumes the source when it was paused.
    package func requestFrame(for client: any FrameClient) {
        guard !pending.contains(where: { $0 === client }) else {
            return
        }
        pending.append(client)
        guard case .paused = sourceState else {
            return
        }
        sourceState = .running
        statistics.resumes += 1
        source.resume()
    }

    /// One display refresh: runs every waiting client in passes of one frame, or pauses the source when none waits.
    package func runFrame() {
        guard !pending.isEmpty else {
            pause()
            return
        }
        lastFrame &+= 1
        statistics.frames += 1
        let tick = FrameTick(number: lastFrame)
        var pass = 0
        while !pending.isEmpty, pass < Self.passesPerFrame {
            pass += 1
            let clients = pending
            pending.removeAll(keepingCapacity: true)
            for client in clients {
                client.frame(tick)
            }
            statistics.clientRuns += clients.count
        }
        if pending.isEmpty {
            pause()
        }
    }

    /// Stops the source until the next request.
    private func pause() {
        guard case .running = sourceState else {
            return
        }
        sourceState = .paused
        statistics.pauses += 1
        source.pause()
    }
}

/// Whether a frame source delivers refreshes.
nonisolated package enum FrameSourceState: Sendable, Equatable {
    /// No refresh arrives: nothing waits for a frame.
    case paused
    /// Refreshes arrive.
    case running
}

/// Counts of one scheduler, so tests check the idle and coalescing rules with numbers.
nonisolated package struct FrameSchedulerStatistics: Sendable, Equatable {
    /// Frames that ran at least one client.
    package var frames = 0
    /// Client runs across all frames and passes.
    package var clientRuns = 0
    /// Times the source was resumed.
    package var resumes = 0
    /// Times the source was paused.
    package var pauses = 0
}

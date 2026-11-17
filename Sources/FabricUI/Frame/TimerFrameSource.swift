package import FabricCore

/// A frame source that refreshes on a clock instead of a display (`FABRIC_SUITE_FRAMES=timer`, read only by a suite
/// bundle): while resumed it calls the handler once every `period` on the main actor, whether or not any display shows
/// the window, so the acceptance runner reads a window that is hidden, covered or on a dark screen. Paused, it runs
/// nothing: the scheduler pauses it when no client waits, so an idle window does no work, as with the display link.
///
/// The shipping app never uses it; the rows that prove the display path (`scripts/acceptance` rows with
/// `frames="display"`) keep the window's display link.
///
/// ```swift
/// let scheduler = FrameScheduler(source: TimerFrameSource(time: .system))
/// ```
package final class TimerFrameSource: FrameSource {
    /// One refresh of a 60 Hz display.
    package static let defaultPeriod = Duration.nanoseconds(16_666_667)

    /// The clock the refreshes are timed on.
    private let clock: OpenedClock
    /// The activity the ticking task is counted in.
    private let activity: Activity
    /// The time between refreshes.
    private let period: Duration
    /// The handler the scheduler connected.
    private var handler: (@MainActor () -> Void)?
    /// The task that ticks while the source is resumed; nil while paused.
    private var ticking: Task<Void, Never>?

    /// A paused source refreshing every `period` of `time`'s continuous clock once resumed.
    package init(time: TimeSource, period: Duration = TimerFrameSource.defaultPeriod) {
        clock = OpenedClock.continuous(of: time)
        activity = time.activity
        self.period = period
    }

    /// Whether the source delivers refreshes now.
    package var isTicking: Bool {
        ticking != nil
    }

    /// Sets the refresh handler.
    package func connect(_ handler: @escaping @MainActor () -> Void) {
        self.handler = handler
    }

    /// Starts ticking: the first refresh comes one period from now.
    package func resume() {
        guard ticking == nil else {
            return
        }
        let clock = clock
        let period = period
        let tick: @MainActor () async -> Void = { [weak self] in
            while !Task.isCancelled {
                let due = clock.now.advanced(by: period)
                do throws(CancellationError) {
                    try await clock.sleep(for: period)
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else {
                    return
                }
                Self.noteLateness(due.duration(to: clock.now))
                self.handler?()
            }
        }
        ticking = activity.root("ui.frames.timer", operation: tick)
    }

    /// How late a refresh may run before it is logged.
    package static let lateLimit = Duration.milliseconds(250)

    /// Logs a refresh that ran `late` after it was due, past `lateLimit`: the main thread was busy that long (a
    /// window that stood still). A long read by an assistive client is many short requests the main thread answers
    /// between refreshes, so it leaves no such line; the real-window rows read these lines to tell the two apart (B29).
    private static func noteLateness(_ late: Duration) {
        guard late > lateLimit else {
            return
        }
        let milliseconds = Int(late.components.seconds * 1_000 + late.components.attoseconds / 1_000_000_000_000_000)
        Log.ui.notice("a timer frame ran \(milliseconds, privacy: .public) ms late: the main thread was busy")
    }

    /// Stops ticking; a refresh in progress finishes, and none follows.
    package func pause() {
        ticking?.cancel()
        ticking = nil
    }

    /// Stops the ticking task when the source goes.
    isolated deinit {
        ticking?.cancel()
    }
}

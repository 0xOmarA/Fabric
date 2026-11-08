package import FabricCore
package import FabricStore

/// Tells the app the activity log changed (agent access 11): the recorder posts `agentStatusChanged` at most once per
/// second, on the injected clock, so the app's Agents pane re-reads `access_activity` without a timer of its own and a
/// busy client's calls cost at most one signal a second.
///
/// The first change after a quiet second posts at once; changes within the second after a post are folded into one
/// trailing post when the second ends, so the last change of a burst is never left unannounced.
///
/// ```swift
/// let signal = ActivitySignal(signals: signals, time: time)
/// await signal.changed()      // after each row written
/// ```
package actor ActivitySignal {
    /// The shortest time between two posts (11).
    package static let interval = Duration.seconds(1)

    /// Where the signal is posted.
    private let signals: any ProcessSignals
    /// The clock the interval runs on, opened once.
    private let clock: OpenedClock
    /// The activity the trailing post runs in.
    private let activity: Activity
    /// When the last post went out; `nil` before the first.
    private var lastPost: ClockReading?
    /// The trailing post waiting for the interval to end, if one is scheduled.
    private var trailing: Task<Void, Never>?

    /// A signal posting into `signals` on `time`'s continuous clock.
    package init(signals: any ProcessSignals, time: TimeSource) {
        self.signals = signals
        clock = OpenedClock.continuous(of: time)
        activity = time.activity
    }

    /// One more row was written or removed.
    package func changed() {
        guard trailing == nil else {
            return
        }
        let now = clock.now
        guard let lastPost, now < lastPost.advanced(by: Self.interval) else {
            post(at: now)
            return
        }
        let due = lastPost.advanced(by: Self.interval)
        let clock = clock
        trailing = activity.root("access.activity.signal") { [weak self] in
            do {
                try await clock.sleep(until: due)
            } catch {
                return
            }
            await self?.fireTrailing()
        }
    }

    /// Stops a trailing post that has not gone out (the server stops).
    package func stop() {
        trailing?.cancel()
        trailing = nil
    }

    /// The trailing post.
    private func fireTrailing() {
        trailing = nil
        post(at: clock.now)
    }

    /// Posts and remembers when.
    private func post(at now: ClockReading) {
        lastPost = now
        signals.post(.agentStatusChanged)
    }
}

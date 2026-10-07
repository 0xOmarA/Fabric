package import FabricPresentation
internal import FabricRuntime

/// Waits for the end of the offline grace period (production: the continuous clock; tests: a controlled waiter).
nonisolated package protocol BannerWaiting: Sendable {
    /// Returns after `duration`, or throws when the waiting task is cancelled.
    func wait(for duration: Duration) async throws
}

/// The production waiter, on the continuous clock the offline fact is observed on.
nonisolated package struct ContinuousBannerWaiter: BannerWaiting {
    /// A waiter on `ContinuousClock`.
    package init() {}

    /// Sleeps on the continuous clock.
    package func wait(for duration: Duration) async throws {
        try await ContinuousClock().sleep(for: duration)
    }
}

/// The one banner above the timeline (ES 1.8.11): of everything wrong, the most severe, one at a time.
///
/// The app role feeds it the facts (session, delivery health, connectivity, identity) whenever one changes, and it
/// shows `HealthBanner.select`'s choice. The offline banner needs no event of its own: a path that has been lost for
/// less than the grace period schedules one re-selection for the instant the grace ends, and a newer set of facts
/// replaces that wait. A `catchingUp` health never selects a banner (R2-PERFORMANCE-12).
///
/// ```swift
/// let banners = HealthBannerModel()
/// banners.update(BannerFacts(session: .active, delivery: .healthy, connectivity: .online, identity: .verified, now: .now))
/// ```
package final class HealthBannerModel: StateModel<BannerSelection> {
    /// Waits out the offline grace period.
    private let waiter: any BannerWaiting
    /// The task root.
    private let tasks = ModelTasks()
    /// The newest facts, which a scheduled re-selection works from.
    private var latest: BannerFacts?
    /// The number of the update that may still schedule or apply a re-selection.
    private var generation = 0
    /// How many re-selections were thrown away because newer facts had arrived (tests and diagnostics).
    package private(set) var discardedResults = 0

    /// A model with no banner, waiting out grace periods with `waiter`.
    package init(waiter: any BannerWaiting = ContinuousBannerWaiter()) {
        self.waiter = waiter
        super.init(.none)
    }

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        tasks.count
    }

    /// The banner the facts call for; schedules the offline re-selection when the grace period is still running.
    package func update(_ facts: BannerFacts) {
        generation += 1
        latest = facts
        tasks.cancelAll()
        move(to: HealthBanner.select(facts))
        guard case .offline(let since) = facts.connectivity else {
            return
        }
        let remaining = HealthBanner.offlineGrace - (facts.now - since)
        guard remaining > .zero else {
            return
        }
        let mine = generation
        let waiter = waiter
        tasks.spawn { [weak self] in
            do {
                try await waiter.wait(for: remaining)
            } catch {
                return
            }
            self?.graceEnded(after: remaining, generation: mine)
        }
    }

    /// Re-selects at the instant the offline grace period ended, unless newer facts arrived.
    private func graceEnded(after elapsed: Duration, generation mine: Int) {
        guard mine == generation, let facts = latest else {
            discardedResults += 1
            return
        }
        move(
            to: HealthBanner.select(
                BannerFacts(
                    session: facts.session, delivery: facts.delivery, connectivity: facts.connectivity, identity: facts.identity,
                    now: facts.now.advanced(by: elapsed))))
    }
}

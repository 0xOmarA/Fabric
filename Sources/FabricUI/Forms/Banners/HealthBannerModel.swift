package import FabricCore
package import FabricPresentation
internal import FabricRuntime
internal import Observation

/// The one banner above the timeline (ES 1.8.11): of everything wrong, the most severe, one at a time.
///
/// The app role feeds it the facts (session, delivery health, connectivity, identity) whenever one changes, and it
/// shows `HealthBanner.select`'s choice. The offline banner needs no event of its own: a path that has been lost for
/// less than the grace period schedules one re-selection for the instant the grace ends, and a newer set of facts
/// replaces that wait. A `catchingUp` health never selects a banner (R2-PERFORMANCE-12). The grace period is waited
/// out on the continuous clock of the injected `TimeSource` as a tracked task (backbone 3.7, CR-W13-41), so a test that
/// moves a manual clock past it reads the re-selected banner when `advance` returns.
///
/// ```swift
/// let banners = HealthBannerModel(time: time)
/// banners.update(BannerFacts(session: .active, delivery: .healthy, connectivity: .online, identity: .verified, now: .now))
/// ```
package final class HealthBannerModel: StateModel<BannerSelection> {
    /// Measures the offline grace period.
    private let clock: OpenedClock
    /// The activity the grace wait is counted in.
    private let activity: Activity
    /// The task root.
    private let tasks = ModelTasks()
    /// The newest facts, which a scheduled re-selection works from.
    private var latest: BannerFacts?
    /// The number of the update that may still schedule or apply a re-selection.
    private var generation = 0
    /// How many re-selections were thrown away because newer facts had arrived (tests and diagnostics).
    package private(set) var discardedResults = 0
    /// Observation bookkeeping of `tiers`.
    private let tiersRegistrar = ObservationRegistrar()
    /// The tiers as last chosen.
    private var storedTiers = HealthTiers.none
    /// The cards the user closed this launch (3.20.4): a closed card no longer ranks until the next launch, except the
    /// resource limit's, which returns when the server refuses again after the fact cleared (3.20.5).
    private var dismissed: [HealthBanner] = []

    /// A model with no banner, waiting out grace periods on the continuous clock of `time`.
    package init(time: TimeSource) {
        clock = .continuous(of: time)
        activity = time.activity
        super.init(.none)
    }

    /// The card and the footer's lines the facts call for (DESIGN.md 3.20.1), without the cards the user closed.
    package var tiers: HealthTiers {
        tiersRegistrar.access(self, keyPath: \.tiers)
        return storedTiers
    }

    /// Closes the card of `banner` for this launch; its fact no longer ranks, so the next fact's card or nothing shows.
    package func dismiss(_ banner: HealthBanner) {
        guard !dismissed.contains(banner) else {
            return
        }
        dismissed.append(banner)
        if let latest {
            publish(latest)
        }
    }

    /// Chooses the tiers of `facts`, forgetting a closed resource limit once its fact has cleared.
    private func publish(_ facts: BannerFacts) {
        let present = HealthBanner.tiers(facts)
        dismissed.removeAll { closed in
            guard case .delivery(.resourceLimited) = closed else {
                return false
            }
            return present.card != closed && !present.lines.contains(closed)
        }
        let next = HealthBanner.tiers(facts, dismissed: dismissed)
        guard next != storedTiers else {
            return
        }
        tiersRegistrar.withMutation(of: self, keyPath: \.tiers) {
            storedTiers = next
        }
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
        publish(facts)
        guard case .offline(let since) = facts.connectivity else {
            return
        }
        let remaining = HealthBanner.offlineGrace - (facts.now - since)
        guard remaining > .zero else {
            return
        }
        let mine = generation
        let clock = clock
        tasks.spawn(tracked: activity, "banner.offlineGrace") { [weak self] in
            do throws(CancellationError) {
                try await clock.sleep(for: remaining)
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
        let ended = BannerFacts(
            session: facts.session, delivery: facts.delivery, connectivity: facts.connectivity, identity: facts.identity,
            now: facts.now.advanced(by: elapsed))
        latest = ended
        move(to: HealthBanner.select(ended))
        publish(ended)
    }
}

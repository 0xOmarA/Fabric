package import FabricCore
package import FabricSync

/// The fetches by ID of the events a view wants and the store lacks (a pinned message, an active server notice), each in
/// the background and each until it ends for good (DC 8.8): the event is stored, or the server refused it or does not
/// have it. A fetch that could not be answered now (`unavailable`: the request failed, or the loader's retry instant for
/// it has not come, when it answers without a request or a commit) is tried again after the best-effort backoff of its
/// attempt on `clock`, capped at 600 s, so an event is never left missing for good while it is wanted and never asked
/// for in a flood; the loader's single flight and retry instants still decide whether a request goes out.
///
/// The view never waits on a fetch: it reads again at the commit a fetch makes (the event stored, an outcome
/// remembered), so a slow or unanswered request never holds a read back. A read that still wants an event whose fetch
/// waits out its backoff asks the loader again at once (the account became the owner, sync moved on): the loader sends
/// no request before its own retry instant for the event, so this never adds requests, and the fetch then waits again.
///
/// ```swift
/// fetches.want(Set(read.missing))   // starts what is new, stops what is no longer wanted
/// ```
package final class MissingEventFetches {
    /// Fetches events by ID through the account's loader.
    private let events: any EventFetching
    /// The clock the retries wait on.
    private let clock: any Clock<Duration>
    /// The fetches.
    private let tasks: ModelTasks
    /// The fetch of each wanted event that has not ended for good.
    private var running: [PinnedEventReference: ModelTask] = [:]
    /// The wanted events whose fetch waits out its backoff.
    private var waiting: Set<PinnedEventReference> = []
    /// How many fetches were asked of the loader, retries included (tests and diagnostics).
    package private(set) var asked = 0

    /// Fetches through `events`, waiting between tries on `clock`, counting its tasks in `census`.
    package init(events: any EventFetching, clock: any Clock<Duration>, census: ResourceCensus) {
        self.events = events
        self.clock = clock
        tasks = ModelTasks(census: census)
    }

    /// Fetches every event of `wanted` that is not being fetched, and stops fetching the ones no longer wanted.
    package func want(_ wanted: Set<PinnedEventReference>) {
        for (reference, task) in running where !wanted.contains(reference) || waiting.contains(reference) {
            task.cancel()
            running[reference] = nil
            waiting.remove(reference)
        }
        for reference in wanted where running[reference] == nil {
            running[reference] = tasks.spawnCancellable { [weak self] in
                await self?.fetch(reference)
            }
        }
    }

    /// The events being fetched (tests).
    package var fetching: Set<PinnedEventReference> {
        Set(running.keys)
    }

    /// The tasks it owns (tests check none outlives it).
    package var runningTasks: Int {
        tasks.count
    }

    /// Stops every fetch.
    package func stop() {
        running = [:]
        waiting = []
        tasks.cancelAll()
    }

    /// Fetches `reference` until it ends for good or is no longer wanted.
    private func fetch(_ reference: PinnedEventReference) async {
        var attempt = 1
        while !Task.isCancelled {
            asked += 1
            let load = await events.fetch(reference.event, in: reference.room)
            // A fetch stopped meanwhile changes nothing: a newer fetch of the same event may hold its place.
            guard !Task.isCancelled else {
                return
            }
            switch load {
            case .stored, .notFound, .forbidden:
                running[reference] = nil
                return
            case .unavailable, .storeFailed:
                let tried = (try? RetryAttempt(attempt)) ?? .first
                waiting.insert(reference)
                do {
                    try await clock.sleep(for: RetryPolicy.backoff(profile: .bestEffort, attempt: tried, jitter: .none))
                } catch {
                    return
                }
                waiting.remove(reference)
                attempt = min(attempt + 1, 30)
            }
        }
    }
}

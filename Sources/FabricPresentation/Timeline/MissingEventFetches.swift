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
/// waits out its backoff asks the loader once more at once (the account became the owner, sync moved on), beside the
/// waiting retry, which keeps its place in the backoff: so the retries go out 2 s, 4 s, 8 s ... 600 s apart however
/// often the view reads, and the loader, which sends no request before its own retry instant for the event, never
/// sends more for that extra ask. An extra ask that ends the fetch for good (stored, refused, not found) stops the retry.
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
    /// The extra ask of each waiting event a read still wanted, while it runs.
    private var extraAsks: [PinnedEventReference: ModelTask] = [:]
    /// The asks of the loader not yet handled.
    private var asking = 0
    /// The callers of `untilIdle()` waiting.
    private var idle: [TrackedResumer<Void, Never>] = []
    /// How many fetches were asked of the loader, retries included (tests and diagnostics).
    package private(set) var asked = 0

    /// Fetches through `events`, waiting between tries on `clock`, counting its tasks in `census`.
    package init(events: any EventFetching, clock: any Clock<Duration>, census: ResourceCensus) {
        self.events = events
        self.clock = clock
        tasks = ModelTasks(census: census)
    }

    /// Fetches every event of `wanted` that is not being fetched, asks once more for each one whose fetch waits out its
    /// backoff, and stops fetching the ones no longer wanted.
    package func want(_ wanted: Set<PinnedEventReference>) {
        for (reference, task) in running where !wanted.contains(reference) {
            task.cancel()
            end(reference)
        }
        for reference in wanted {
            if running[reference] == nil {
                running[reference] = tasks.spawnCancellable { [weak self] in
                    await self?.fetch(reference)
                }
            } else if waiting.contains(reference), extraAsks[reference] == nil {
                extraAsks[reference] = tasks.spawnCancellable { [weak self] in
                    await self?.askOnceMore(reference)
                }
            }
        }
    }

    /// The events being fetched (tests).
    package var fetching: Set<PinnedEventReference> {
        Set(running.keys)
    }

    /// The events whose fetch waits out its backoff (tests).
    package var waitingCount: Int {
        waiting.count
    }

    /// The tasks it owns (tests check none outlives it).
    package var runningTasks: Int {
        tasks.count
    }

    /// Returns once no fetch is asking the loader (tests): each wanted event's fetch then waits out its backoff or ended.
    package func untilIdle() async {
        guard asking > 0 else {
            return
        }
        await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
            idle.append(resumer)
        }
    }

    /// Stops every fetch.
    package func stop() {
        running = [:]
        waiting = []
        extraAsks = [:]
        tasks.cancelAll()
    }

    /// Fetches `reference` until it ends for good or is no longer wanted.
    private func fetch(_ reference: PinnedEventReference) async {
        var attempt = 1
        while !Task.isCancelled {
            let load = await ask(reference)
            // A fetch stopped meanwhile changes nothing: a newer fetch of the same event may hold its place.
            guard !Task.isCancelled else {
                askEnded()
                return
            }
            switch load {
            case .stored, .notFound, .forbidden:
                end(reference)
                askEnded()
                return
            case .unavailable, .storeFailed:
                let tried = (try? RetryAttempt(attempt)) ?? .first
                waiting.insert(reference)
                askEnded()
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

    /// A read still wants `reference` while its fetch waits out its backoff: asks the loader once, leaving the retry's
    /// wait as it is, and ends the fetch when the answer is final.
    private func askOnceMore(_ reference: PinnedEventReference) async {
        let load = await ask(reference)
        guard !Task.isCancelled else {
            askEnded()
            return
        }
        extraAsks[reference] = nil
        switch load {
        case .stored, .notFound, .forbidden:
            running[reference]?.cancel()
            end(reference)
        case .unavailable, .storeFailed:
            break
        }
        askEnded()
    }

    /// Asks the loader for `reference`, counted until `askEnded()`.
    private func ask(_ reference: PinnedEventReference) async -> EventLoad {
        asked += 1
        asking += 1
        return await events.fetch(reference.event, in: reference.room)
    }

    /// An ask of the loader was handled.
    private func askEnded() {
        asking -= 1
        guard asking == 0 else {
            return
        }
        let waiters = idle
        idle = []
        waiters.forEach { $0.resume(returning: ()) }
    }

    /// Forgets `reference`'s fetch, its wait and its extra ask.
    private func end(_ reference: PinnedEventReference) {
        running[reference] = nil
        waiting.remove(reference)
        extraAsks.removeValue(forKey: reference)?.cancel()
    }
}

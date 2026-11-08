internal import Synchronization

/// The number of live objects of one kind in one `ResourceCensus` (backbone 6.4, CR-W13-27): connections, statements,
/// open files, subscribers, timers, cache entries. A leak check reads it before and after N operations and asserts an
/// exact delta, so one object left behind per operation shows as N instead of hiding in a footprint reading.
///
/// It costs one relaxed atomic per open; a close is a relaxed load, a sequentially consistent compare-exchange of the
/// count and a sequentially consistent read of whether a wait is parked, taking a lock only when one is, so it ships
/// in release builds and capability tests count the production composition. A counter belongs to the census that
/// made it (`ResourceCensus.counter(_:)`); two censuses never share one, so parallel tests never see each other's objects.
///
/// An object whose end comes after its owner went away (a model's task unwinding after its model was released) is
/// awaited with `untilLive(atMost:)`, which the close that makes the count returns, instead of polling the count.
///
/// ```swift
/// let connections = census.counter(CensusName("sqlite.connections"))
/// connections.opened()
/// defer { connections.closed() }
/// ```
package final class LiveCounter: Sendable {
    /// What the counter counts, as the census lists it.
    package let name: CensusName
    /// Opens minus closes. Never below zero: a close with nothing open is counted in `faults` instead.
    private let count = Atomic<Int>(0)
    /// Closes that found nothing open: a site that closes twice or closes what it never opened.
    private let faults = Atomic<Int>(0)
    /// The waits for the count to fall, by ticket; taken only by a wait and by a close while one is parked.
    private let waits = Mutex(CountWaits())
    /// How many waits are parked, so a close with none parked takes no lock.
    private let parkedWaits = Atomic<Int>(0)

    /// A counter at zero; only a census makes one, so every counter is listed in exactly one census.
    init(name: CensusName) {
        self.name = name
    }

    /// The objects live now.
    package var current: Int {
        count.load(ordering: .relaxed)
    }

    /// The closes that found nothing open. Zero whenever every site pairs its opens and closes.
    package var imbalances: Int {
        faults.load(ordering: .relaxed)
    }

    /// One more object is live: called where the object is created or the resource is acquired.
    package func opened() {
        count.wrappingAdd(1, ordering: .relaxed)
    }

    /// One object fewer is live: called where it is destroyed or released. A close with nothing open leaves the count
    /// at zero and records an imbalance, so a double close cannot cancel out a leak elsewhere.
    ///
    /// The decrement and the read of the parked waits are sequentially consistent, as a wait's registration and its read
    /// of the count are, so either the close sees the wait parked and wakes it or the wait sees the decremented count.
    package func closed() {
        var seen = count.load(ordering: .relaxed)
        while seen > 0 {
            let exchange = count.compareExchange(expected: seen, desired: seen &- 1, ordering: .sequentiallyConsistent)
            if exchange.exchanged {
                if parkedWaits.load(ordering: .sequentiallyConsistent) > 0 {
                    wakeSatisfiedWaits()
                }
                return
            }
            seen = exchange.original
        }
        faults.wrappingAdd(1, ordering: .relaxed)
    }

    /// Returns `.reached` once at most `limit` objects are live (at once when that already holds), resumed by the close
    /// that makes it, or `.cancelled` when the calling task is cancelled first (CR-W13-70). A test whose objects end after
    /// their owner went away (the tasks of a released model, which count until their operation returns) waits here for
    /// the count to fall; objects that never end leave the test parked for the runner's no-progress watchdog instead of
    /// reading a count early. The wait is a tracked wait (backbone 3.7).
    @discardableResult
    package func untilLive(atMost limit: Int) async -> ActivityWaitEnd {
        let ticket = waits.withLock { $0.issue() }
        return await withTaskCancellationHandler {
            await TrackedContinuation.wait { (resumer: TrackedResumer<ActivityWaitEnd, Never>) in
                let now = waits.withLock { state -> ActivityWaitEnd? in
                    state.parked[ticket] = CountWait(limit: limit, resumer: resumer)
                    parkedWaits.wrappingAdd(1, ordering: .sequentiallyConsistent)
                    let end: ActivityWaitEnd?
                    if count.load(ordering: .sequentiallyConsistent) <= limit {
                        end = .reached
                    } else if Task.isCancelled {
                        end = .cancelled
                    } else {
                        end = nil
                    }
                    if end != nil {
                        state.parked[ticket] = nil
                        parkedWaits.wrappingSubtract(1, ordering: .sequentiallyConsistent)
                    }
                    return end
                }
                if let now {
                    resumer.resume(returning: now)
                }
            }
        } onCancel: {
            let wait = waits.withLock { state -> CountWait? in
                guard let wait = state.parked.removeValue(forKey: ticket) else {
                    return nil
                }
                parkedWaits.wrappingSubtract(1, ordering: .sequentiallyConsistent)
                return wait
            }
            wait?.resumer.resume(returning: .cancelled)
        }
    }

    /// Ends the parked waits the count now satisfies.
    private func wakeSatisfiedWaits() {
        let woken = waits.withLock { state -> [TrackedResumer<ActivityWaitEnd, Never>] in
            let current = count.load(ordering: .sequentiallyConsistent)
            let satisfied = state.parked.filter { current <= $0.value.limit }
            for ticket in satisfied.keys {
                state.parked[ticket] = nil
            }
            parkedWaits.wrappingSubtract(satisfied.count, ordering: .sequentiallyConsistent)
            return satisfied.values.map(\.resumer)
        }
        woken.forEach { $0.resume(returning: .reached) }
    }

    /// A table the site owns went from `before` to `after` entries: one `opened()` per entry added or one `closed()`
    /// per entry removed (CR-W13-70). For a site whose objects are entries of its own table (a cache, a schedule), so
    /// one call after each change keeps the count equal to the table's size, whatever the change did.
    package func moved(from before: Int, to after: Int) {
        if after > before {
            count.wrappingAdd(after &- before, ordering: .relaxed)
        } else {
            for _ in after..<before {
                closed()
            }
        }
    }

    /// A token that keeps one object counted for as long as it lives: for a site that has an owner object.
    package func token() -> LiveToken {
        LiveToken(counting: self)
    }
}

/// The parked waits of one `LiveCounter` and the last ticket handed out.
private struct CountWaits: Sendable {
    /// The waits still parked, by ticket.
    var parked: [UInt64: CountWait] = [:]
    /// The last ticket handed out: a sequence for telling waits apart, not a count of objects.
    private var lastTicket: UInt64 = 0

    /// A ticket no wait of this counter had before.
    mutating func issue() -> UInt64 {
        lastTicket &+= 1
        return lastTicket
    }
}

/// One wait for a `LiveCounter` to fall to `limit`.
private struct CountWait: Sendable {
    /// The most objects that may still be live.
    let limit: Int
    /// Ends the wait.
    let resumer: TrackedResumer<ActivityWaitEnd, Never>
}

/// One live object of a `LiveCounter`, counted from its creation to its deinit (backbone 6.4): an owner object stores
/// it, so the count follows the owner's lifetime with no close to forget.
///
/// ```swift
/// final class FileByteSource {
///     private let live: LiveToken
///     init(census: ResourceCensus) { live = census.counter(CensusName("files.open")).token() }
/// }
/// ```
package final class LiveToken: Sendable {
    /// The counter this token is counted in.
    private let counter: LiveCounter

    /// Counts one more live object in `counter` until this token is released.
    package init(counting counter: LiveCounter) {
        self.counter = counter
        counter.opened()
    }

    /// The owner went away: one object fewer.
    deinit {
        counter.closed()
    }
}

internal import Synchronization

/// The number of live objects of one kind in one `ResourceCensus` (backbone 6.4, CR-W13-27): connections, statements,
/// open files, subscribers, timers, cache entries. A leak check reads it before and after N operations and asserts an
/// exact delta, so one object left behind per operation shows as N instead of hiding in a footprint reading.
///
/// It costs one relaxed atomic per open and per close, so it ships in release builds and capability tests count the
/// production composition. A counter belongs to the census that made it (`ResourceCensus.counter(_:)`); two censuses
/// never share one, so parallel tests never see each other's objects.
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
    package func closed() {
        var seen = count.load(ordering: .relaxed)
        while seen > 0 {
            let exchange = count.compareExchange(expected: seen, desired: seen &- 1, ordering: .relaxed)
            if exchange.exchanged {
                return
            }
            seen = exchange.original
        }
        faults.wrappingAdd(1, ordering: .relaxed)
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

/// One piece of work per key at a time, inside an actor: the first caller of a key does the work, every caller
/// that arrives while it runs waits for its result (DC 7.4 "one request per room and direction", 8.8 "concurrent
/// callers share one request").
///
/// Every method is synchronous, so no access to the actor's stored value spans a suspension; the waiting itself
/// happens in the actor through `withCheckedContinuation`. Nothing here starts a task, so cancellation stays
/// with the callers' own tasks (backbone 6.4).
///
/// ```swift
/// guard flights.lead(key) else {
///     return await withCheckedContinuation { flights.wait(for: key, $0) }
/// }
/// let value = await work()
/// flights.finish(key, with: value)
/// return value
/// ```
struct SingleFlight<Key: Hashable & Sendable, Value: Sendable> {
    /// The callers waiting for each key in flight.
    private var waiting: [Key: [CheckedContinuation<Value, Never>]] = [:]

    /// An empty set of flights.
    init() {}

    /// Starts a flight of `key` and returns `true` when none is running; `false` when the caller must wait.
    mutating func lead(_ key: Key) -> Bool {
        guard waiting[key] == nil else {
            return false
        }
        waiting[key] = []
        return true
    }

    /// Queues a caller for the running flight of `key`.
    mutating func wait(for key: Key, _ continuation: CheckedContinuation<Value, Never>) {
        waiting[key, default: []].append(continuation)
    }

    /// Ends the flight of `key`, handing `value` to every waiting caller.
    mutating func finish(_ key: Key, with value: Value) {
        let waiters = waiting.removeValue(forKey: key) ?? []
        for waiter in waiters {
            waiter.resume(returning: value)
        }
    }

    /// Whether `key` is in flight.
    func isInFlight(_ key: Key) -> Bool {
        waiting[key] != nil
    }

    /// The callers waiting for the flight of `key`.
    func waiters(of key: Key) -> Int {
        waiting[key]?.count ?? 0
    }
}

internal import FabricCore

/// One piece of work per key at a time, inside an actor: the first caller of a key does the work, every caller
/// that arrives while it runs waits for its result (DC 7.4 "one request per room and direction", 8.8 "concurrent
/// callers share one request").
///
/// Every method is synchronous, so no access to the actor's stored value spans a suspension; the waiting itself
/// happens in the actor through `TrackedContinuation`, so a joined caller is a parked task to a test's manual clock
/// (backbone 3.7) and a test can tell that a second caller joined rather than ran its own request. Nothing here starts
/// a task, so cancellation stays with the callers' own tasks (backbone 6.4).
///
/// ```swift
/// guard case .leading = flights.lead(key) else {
///     return await TrackedContinuation.wait { flights.wait(for: key, $0) }
/// }
/// let value = await work()
/// flights.finish(key, with: value)
/// return value
/// ```
struct SingleFlight<Key: Hashable & Sendable, Value: Sendable> {
    /// The callers waiting for each key in flight.
    private var waiting: [Key: [TrackedResumer<Value, Never>]] = [:]

    /// An empty set of flights.
    init() {}

    /// Starts a flight of `key` when none is running and says whether the caller leads it or joins the running
    /// one.
    mutating func lead(_ key: Key) -> FlightRole {
        guard waiting[key] == nil else {
            return .joining
        }
        waiting[key] = []
        return .leading
    }

    /// Queues a caller for the running flight of `key`.
    mutating func wait(for key: Key, _ resumer: TrackedResumer<Value, Never>) {
        waiting[key, default: []].append(resumer)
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

/// The part a caller of `SingleFlight.lead(_:)` plays in the flight of its key.
enum FlightRole: Sendable, Equatable {
    /// No flight was running: the caller does the work and finishes the flight with its result.
    case leading
    /// A flight is running: the caller waits for its result through `SingleFlight.wait(for:_:)`.
    case joining
}

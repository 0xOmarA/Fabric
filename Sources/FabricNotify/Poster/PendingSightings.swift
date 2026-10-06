internal import FabricCore

/// The in-memory instants at which one reconciler instance first saw each pending first present (PN 1.3.5), on the
/// awake clock, for the stale rules of PN 1.8.3 and 1.8.1.
///
/// A row pending when the instance prepared is inherited: a previous owner or process instance decided it, so an
/// add may have happened without a record, and it counts as stale at once. Any other row is stale once it has
/// waited `staleAfter` (120 s) of awake time since this instance first saw it. Nothing here is persisted: a new
/// instance starts with every pending row inherited, which is the conservative reading.
///
/// ```swift
/// var sightings = PendingSightings(inherited: firstSnapshotIdentifiers)
/// sightings.observe(pendingIdentifiers, at: awake.elapsed())
/// let sighting = sightings.state(of: identifier, at: awake.elapsed())
/// ```
struct PendingSightings: Sendable {
    /// How long a first present may wait before it is stale.
    static let staleAfter: Duration = .seconds(120)

    /// Rows pending when the instance prepared.
    private var inherited: Set<NotificationIdentifier>
    /// When this instance first saw each other pending first present.
    private var firstSeen: [NotificationIdentifier: Duration] = [:]

    /// Sightings whose inherited set is `inherited`.
    init(inherited: Set<NotificationIdentifier>) {
        self.inherited = inherited
    }

    /// Records the first sighting of each of `pending` at `now`, and forgets rows that are no longer pending first
    /// presents (added, withdrawn, rejected), so memory stays bounded by the open rows.
    mutating func observe(_ pending: Set<NotificationIdentifier>, at now: Duration) {
        inherited.formIntersection(pending)
        firstSeen = firstSeen.filter { pending.contains($0.key) }
        for identifier in pending where !inherited.contains(identifier) && firstSeen[identifier] == nil {
            firstSeen[identifier] = now
        }
    }

    /// Whether `identifier` is stale at `now`.
    func state(of identifier: NotificationIdentifier, at now: Duration) -> PendingSighting {
        guard !inherited.contains(identifier), let seen = firstSeen[identifier] else {
            return .stale
        }
        return now - seen > Self.staleAfter ? .stale : .fresh
    }

    /// The awake instant at which the earliest of `identifiers` that is still fresh becomes stale.
    func nextStaleness(of identifiers: [NotificationIdentifier]) -> Duration? {
        identifiers.compactMap { identifier -> Duration? in
            guard !inherited.contains(identifier), let seen = firstSeen[identifier] else {
                return nil
            }
            return seen + Self.staleAfter
        }.min()
    }
}

/// Awake time since an instant, read from the suspending clock of a `TimeSource` (backbone 3.7), which stops while
/// the machine sleeps.
struct AwakeTimeline: Sendable {
    /// Reads the elapsed time.
    private let reader: any AwakeReading

    /// A timeline starting now on `clock`.
    init(clock: any Clock<Duration>) {
        reader = Self.open(clock)
    }

    /// Awake time since the timeline started.
    func elapsed() -> Duration {
        reader.elapsed()
    }

    /// Opens the existential clock.
    private static func open<C: Clock<Duration>>(_ clock: C) -> any AwakeReading {
        ClockReading(clock: clock, start: clock.now)
    }
}

/// Elapsed time on one concrete clock.
private protocol AwakeReading: Sendable {
    /// Time since the start.
    func elapsed() -> Duration
}

/// Elapsed time on a clock of type `C`.
private struct ClockReading<C: Clock<Duration>>: AwakeReading {
    /// The clock.
    let clock: C
    /// Where the timeline started.
    let start: C.Instant

    /// Time since `start`.
    func elapsed() -> Duration {
        start.duration(to: clock.now)
    }
}

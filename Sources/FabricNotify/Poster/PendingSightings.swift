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
/// var sightings = PendingSightings(inherited: firstScan.firstPresents)
/// sightings.observe(scan.firstPresents, at: awake.elapsed())
/// let sighting = sightings.state(of: key, at: awake.elapsed())
/// ```
struct PendingSightings: Sendable {
    /// How long a first present may wait before it is stale.
    static let staleAfter: Duration = .seconds(120)

    /// Each pending first present this instance knows: how it was first seen, and the last pass that saw it.
    private var rows: [PresentedKey: Sighting] = [:]
    /// The number of the pass observing now.
    private var pass = 0

    /// Sightings whose inherited rows are `inherited`.
    init(inherited: [FirstPresent]) {
        for firstPresent in inherited {
            rows[firstPresent.key] = Sighting(first: .inherited, lastPass: pass)
        }
    }

    /// Records the first sighting at `now` of each of `pending` (every pending first present of a pass), and forgets
    /// rows that are no longer pending first presents (added, withdrawn, rejected), so memory stays bounded by the
    /// open rows. The table is updated in place: a pass over a backlog of thousands of pending rows adds 64 of them,
    /// and rebuilding the table, or a set of every pending key, on every pass made the reconciler allocate them whole
    /// each time.
    mutating func observe(_ pending: [FirstPresent], at now: Duration) {
        pass &+= 1
        for firstPresent in pending {
            if rows[firstPresent.key] != nil {
                rows[firstPresent.key]?.lastPass = pass
            } else {
                rows[firstPresent.key] = Sighting(first: .seen(now), lastPass: pass)
            }
        }
        var gone: [PresentedKey] = []
        for (key, sighting) in rows where sighting.lastPass != pass {
            gone.append(key)
        }
        for key in gone {
            rows[key] = nil
        }
    }

    /// Whether the row of `key` is stale at `now`: it is from the instant it has waited `staleAfter`, the instant
    /// `nextStaleness(of:)` names, so the pass timed for that instant finds it stale. A pass that found it still fresh
    /// there would time the next pass for the same instant again, and a clock that does not move by itself would never
    /// leave it.
    func state(of key: PresentedKey, at now: Duration) -> PendingSighting {
        guard case .seen(let seen) = rows[key]?.first else {
            return .stale
        }
        return now - seen >= Self.staleAfter ? .stale : .fresh
    }

    /// The awake instant at which the earliest of the rows of `keys` that is still fresh becomes stale.
    func nextStaleness(of keys: [PresentedKey]) -> Duration? {
        keys.compactMap { key -> Duration? in
            guard case .seen(let seen) = rows[key]?.first else {
                return nil
            }
            return seen + Self.staleAfter
        }.min()
    }
}

/// What the sightings know of one pending first present.
private struct Sighting: Sendable {
    /// How it was first seen.
    let first: FirstSighting
    /// The last pass that saw it pending.
    var lastPass: Int
}

/// How a pending first present was first seen.
private enum FirstSighting: Sendable {
    /// Pending when the instance prepared: decided by a previous owner or process instance, stale at once.
    case inherited
    /// First seen by this instance at this awake instant.
    case seen(Duration)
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

/// What one reconciler instance knows of the delivered rows the delivered list lacks, so that only a notification the
/// user really removed is recorded as dismissed (PN 1.8.3 step 4).
///
/// macOS lists an add some time after the add completed: 0.1 s at rest, 2.5 s under load on the owner's Mac (acceptance
/// E8, 2026-11-13). A notification the previous owner added just before it let the account go can therefore be missing
/// from the new owner's first listings, and reading it as dismissed made the new owner record a dismissal and then remove
/// the notification once macOS listed it. So a missing row counts as dismissed at once only when this instance knows the
/// notification reached the list: it was in the delivered list of this instance's previous pass, or this instance added
/// it (its own presenter reports its unlisted adds, `UnlistedAdds`). A missing row this instance never saw listed is a
/// dismissal only once every pass for `confirmAfter` of awake time has found it missing; one that appears is forgotten.
///
/// ```swift
/// var absences = AbsenceSightings()
/// let missing = absences.sort(summary.dismissed, at: now)   // .confirmed are dismissals, .unconfirmed wait
/// absences.passed(listed: delivered, added: adds)
/// ```
struct AbsenceSightings: Sendable {
    /// How long a row this instance never saw listed must stay missing before it is a dismissal.
    static let confirmAfter: Duration = .seconds(10)

    /// The delivered list of the previous pass.
    private var listed = DeliveredList.empty
    /// The identifiers this instance added since that listing.
    private var added: Set<NotificationIdentifier> = []
    /// When this instance first found each row it never saw listed missing.
    private var missingSince: [NotificationIdentifier: Duration] = [:]

    /// Splits `missing` (delivered rows the delivered list lacks) at `now` into dismissals and rows still waiting, and
    /// starts the wait of each row found missing for the first time; rows no longer missing are forgotten.
    mutating func sort(_ missing: [NotificationIdentifier], at now: Duration) -> MissingRows {
        var confirmed: [NotificationIdentifier] = []
        var waiting: [NotificationIdentifier] = []
        var still: [NotificationIdentifier: Duration] = [:]
        for identifier in missing {
            if listed.contains(identifier) || added.contains(identifier) {
                confirmed.append(identifier)
                continue
            }
            let since = missingSince[identifier] ?? now
            if now - since >= Self.confirmAfter {
                confirmed.append(identifier)
            } else {
                waiting.append(identifier)
                still[identifier] = since
            }
        }
        missingSince = still
        return MissingRows(confirmed: confirmed, waiting: waiting)
    }

    /// Notes what a pass learned: the delivered list it read and the identifiers it added.
    mutating func passed(listed: DeliveredList, added: [NotificationIdentifier]) {
        self.listed = listed
        self.added = Set(added)
    }

    /// The awake instant at which the earliest waiting row becomes a dismissal, if any waits.
    var nextConfirmation: Duration? {
        missingSince.values.min().map { $0 + Self.confirmAfter }
    }
}

/// The delivered rows a pass found missing from the delivered list, sorted by `AbsenceSightings`.
struct MissingRows: Sendable, Equatable {
    /// Dismissed by the user.
    let confirmed: [NotificationIdentifier]
    /// Not listed yet as far as this instance knows: neither recorded nor re-added this pass.
    let waiting: [NotificationIdentifier]
}

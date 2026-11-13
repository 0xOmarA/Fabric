internal import FabricCore
internal import FabricStore

/// Whether the recipients' device lists are current enough to share with (EI 1.14, 1.17; C38).
///
/// A user not followed yet starts being tracked and is queried; a list whose last query is older than seven
/// days of homeserver time is marked dirty and queried again before sharing; a `neverQueried` or `dirty` list
/// is being queried. Those users are `pending` and the send waits for them, bounded (`deviceListsQuerying`).
/// A `fresh` list is settled; so is a `failing` one, whose server could not answer: the send shares with the
/// devices it knows rather than wait on a dead server (C31), and a user with none becomes a deferred recipient.
///
/// ```swift
/// let lists = try DeviceListReadiness(tracker: tracker).check(users, now: now, in: &txn)
/// if !lists.pending.isEmpty { ... }   // wait, bounded
/// ```
struct DeviceListReadiness {
    /// How old a fresh list may be before a share re-queries it (EI 1.14).
    static let revalidation = Duration.seconds(7 * 24 * 3_600)

    /// Tracks users and makes sure the query loop runs.
    let tracker: DeviceTracker

    /// Checks `users`, tracking and re-querying as needed; returns the users still being queried.
    func check(_ users: [UserNamed], now: ServerInstant, in txn: inout WriteTransaction) throws(StoreFailure) -> ListCheck {
        var untracked: [UserId] = []
        var stale: [UserId] = []
        var pending: [UserNamed] = []
        var failing: [UserNamed] = []
        for user in users {
            switch try TrackedUserStore.user(user.nid, in: txn) {
            case .confirmedAbsent:
                untracked.append(user.id)
                pending.append(user)
            case .found(let record):
                switch (record.tracking, record.listState) {
                case (.untracked, _):
                    untracked.append(user.id)
                    pending.append(user)
                case (.tracked, .neverQueried), (.tracked, .dirty):
                    pending.append(user)
                case (.tracked, .fresh):
                    if Self.needsRevalidation(record.validation, now: now) {
                        stale.append(user.id)
                        pending.append(user)
                    }
                case (.tracked, .failing):
                    failing.append(user)
                }
            }
        }
        if !untracked.isEmpty {
            try tracker.track(untracked, in: &txn)
        }
        if !stale.isEmpty {
            try tracker.markDirty(stale, in: &txn)
        }
        if !pending.isEmpty {
            try tracker.requestQueries(in: &txn)
        }
        return ListCheck(pending: pending, failing: failing)
    }

    /// Whether a fresh list validated at `validation` is older than the revalidation period at `now`; a list
    /// no clock dated (an answer without a `Date` before any answer told a time, or a harness without a clock) cannot be
    /// measured and is not re-queried for age. An owner stamps an undated answer on the account clock
    /// (`QueryKeysKind`), so its lists are always measured.
    static func needsRevalidation(_ validation: ListValidation, now: ServerInstant) -> Bool {
        switch validation {
        case .never: false
        case .at(let instant): instant.advanced(by: revalidation) < now
        }
    }
}

/// The result of a device-list check.
struct ListCheck: Sendable, Equatable {
    /// Users whose lists are being queried.
    let pending: [UserNamed]
    /// Users whose server could not answer the last queries.
    let failing: [UserNamed]

    /// Users without a current list, pending or failing: those with no known device become deferred recipients
    /// once the send stops waiting.
    var unsettled: Set<UserNid> {
        Set(pending.map(\.nid)).union(failing.map(\.nid))
    }
}

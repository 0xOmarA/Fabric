internal import FabricCore
internal import FabricStore

/// Whether the recipients' device lists are current enough to share with (EI 1.14, 1.17; C38).
///
/// A user not followed yet starts being tracked and is queried; a list whose last query is older than seven
/// days of homeserver time is marked dirty and queried again before sharing; a `neverQueried` or `dirty` list
/// is being queried. Those users are `pending` and the send waits for them, bounded (`deviceListsQuerying`).
/// A `fresh` list is settled; so is a `failing` one, whose server could not answer: the send shares with the
/// devices it knows rather than wait on a dead server (C31), and a user with none becomes a deferred recipient. A send
/// that meets a failing list also asks for it again at once (marks it dirty) without waiting for the answer: if the
/// server answers, the user's devices get the key late from the recorded index (deferred recipients) or with the next
/// message; the owner's timer asks for it again on its own pace otherwise (`FailingListRetries`, the audit's A-2). A list
/// asked again after a failure is not waited for either (`consecutiveFailures` above 0), so a member whose server is down
/// never holds a message back for the bound.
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

    /// Checks `users`, tracking and re-querying as needed; returns the users still being queried. A send passes
    /// `failing` `.askAgain`, so a failing list is asked for at once; a late share's completion passes `.leave`, since it
    /// runs because an answer arrived, and asking a dead server again from there would chase it in a loop.
    func check(_ users: [UserNamed], now: ServerInstant, failing failingPolicy: FailingListPolicy = .leave, in txn: inout WriteTransaction)
        throws(StoreFailure) -> ListCheck
    {
        var untracked: [UserId] = []
        var stale: [UserId] = []
        var pending: [UserNamed] = []
        var failing: [UserNamed] = []
        var askAgain: [UserId] = []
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
                case (.tracked, .dirty) where record.consecutiveFailures > 0:
                    // Asked again after its server failed: the send does not wait on that server (C31).
                    failing.append(user)
                case (.tracked, .neverQueried), (.tracked, .dirty):
                    pending.append(user)
                case (.tracked, .fresh):
                    if Self.needsRevalidation(record.validation, now: now) {
                        stale.append(user.id)
                        pending.append(user)
                    }
                case (.tracked, .failing):
                    failing.append(user)
                    if failingPolicy == .askAgain {
                        askAgain.append(user.id)
                    }
                }
            }
        }
        if !untracked.isEmpty {
            try tracker.track(untracked, in: &txn)
        }
        if !stale.isEmpty || !askAgain.isEmpty {
            try tracker.markDirty(stale + askAgain, in: &txn)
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

/// What a device-list check does with a list whose server failed.
enum FailingListPolicy: Sendable, Equatable {
    /// Ask for it again at once, without waiting for the answer (a send).
    case askAgain
    /// Leave it to the owner's timer (a late share's completion).
    case leave
}

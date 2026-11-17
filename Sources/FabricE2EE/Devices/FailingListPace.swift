package import FabricCore
package import FabricStore

/// When a device list whose server failed is asked for again (EI 1.14, C75; the audit's A-2): a growing pause after
/// each failure, 1 minute after the first, then 2, 4, 8, 16, 32 and at most 60 minutes, counted from the stored count of
/// consecutive failures (`tracked_user.failures`); at once for every list already failing when a lease starts, since
/// the server may have come back while nobody owned the account. A list that answers, or that something else marks
/// dirty (a change the server reports, a send that needs it), leaves the pace; one that fails again is asked after the
/// next, longer pause. The pace lives in memory: a new lease starts it anew, at once.
///
/// ```swift
/// pace.observe(failing, at: now)
/// let due = pace.take(at: now)          // mark these dirty; the query loop asks for them
/// let wake = pace.nextLook(at: now)
/// ```
package struct FailingListPace: Sendable {
    /// The pause after the first failure.
    package static let first = Duration.seconds(60)
    /// The longest pause.
    package static let longest = Duration.seconds(60 * 60)

    /// Each failing list's next ask, nil while its ask is out (until it is seen failing again, or leaves).
    private var entries: [UserNid: Entry] = [:]
    /// Whether a first look of this lease happened.
    private var started = false

    /// A pace with nothing known.
    package init() {}

    /// The pause after `failures` consecutive failures: 1 minute doubled for each failure after the first, at most an
    /// hour.
    package static func pause(after failures: Int64) -> Duration {
        let doublings = max(min(failures - 1, 6), 0)
        return min(first * Int(1 << doublings), longest)
    }

    /// Learns the lists failing now: the first look of a lease makes each due at once; a list newly failing, or failing
    /// again after its ask, is due after its pause; a list no longer failing leaves.
    package mutating func observe(_ failing: [FailingList], at now: ClockReading) {
        let firstOfLease = !started
        started = true
        var kept: [UserNid: Entry] = [:]
        for list in failing {
            if firstOfLease {
                kept[list.nid] = Entry(list: list, next: now)
            } else if let entry = entries[list.nid], entry.list.failures == list.failures {
                kept[list.nid] = entry
            } else {
                kept[list.nid] = Entry(list: list, next: now.advanced(by: Self.pause(after: list.failures)))
            }
        }
        entries = kept
    }

    /// The lists due at `now`, in user ID order; each is then out until it is seen failing again or leaves.
    package mutating func take(at now: ClockReading) -> [FailingList] {
        let due = entries.values.filter { $0.next.map { $0 <= now } ?? false }.map(\.list).sorted { $0.user.rawValue < $1.user.rawValue }
        for list in due {
            entries[list.nid]?.next = nil
        }
        return due
    }

    /// When the next list is due, or nil while none waits.
    package func nextLook(at now: ClockReading) -> ClockReading? {
        entries.values.compactMap(\.next).min()
    }

    /// One failing list and its next ask.
    private struct Entry: Sendable {
        /// The list as last seen.
        var list: FailingList
        /// Its next ask.
        var next: ClockReading?
    }
}

/// A tracked user whose last device queries failed.
package struct FailingList: Sendable, Equatable, SQLRowDecodable {
    /// The user's integer.
    package let nid: UserNid
    /// The user.
    package let user: UserId
    /// Consecutive failures so far.
    package let failures: Int64

    /// A list from its parts.
    package init(nid: UserNid, user: UserId, failures: Int64) {
        self.nid = nid
        self.user = user
        self.failures = failures
    }

    /// Decodes `user_nid, user_id, failures`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        nid = try row.userNid(0)
        guard let user = try? UserId(try row.text(1)) else {
            throw row.failure(1, .outOfRange)
        }
        self.user = user
        failures = try row.int64(2)
    }
}

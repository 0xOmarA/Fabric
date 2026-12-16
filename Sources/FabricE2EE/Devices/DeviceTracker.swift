package import FabricCore
package import FabricStore
package import FabricWork

/// Which users' device lists Fabric follows and when they are queried (EI 1.14): the entry point for the sync
/// batch, membership changes and later the encryption service.
///
/// Every change that leaves a list needing a query (a new tracked user, a dirty mark, a lost continuity) makes
/// sure the one live `e2ee.queryKeys` loop exists, in the same transaction; nothing here awaits the network
/// (C40). The loop's idempotency key is the same for every caller, so creating it while it is live is a no-op
/// and its next `prepare` picks the new users.
///
/// ```swift
/// let tracker = DeviceTracker(creator: IntentCreator(kinds: registry))
/// try tracker.track([bob, carol], in: &txn)          // joined an encrypted room
/// try tracker.markDirty([bob], in: &txn)             // device_lists.changed
/// ```
package struct DeviceTracker: Sendable {
    /// Creates the query loop.
    private let creator: IntentCreator

    /// A tracker creating its intents through `creator`, whose registry holds `QueryKeysKind`.
    package init(creator: IntentCreator) {
        self.creator = creator
    }

    /// Follows the lists of `users` (interning them); returns how many started or resumed being tracked, each
    /// of which needs a query.
    @discardableResult
    package func track(_ users: [UserId], in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        var changed = 0
        for user in users {
            switch try TrackedUserStore.track(user, nid: try txn.intern(user), in: &txn) {
            case .started, .resumed: changed += 1
            case .alreadyTracked: break
            }
        }
        if changed > 0 {
            try requestQueries(in: &txn)
        }
        return changed
    }

    /// Marks the lists of tracked users among `users` dirty; returns how many were tracked.
    @discardableResult
    package func markDirty(_ users: [UserId], in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        var marked = 0
        for user in users {
            guard case .interned(let nid) = try txn.lookup(user) else {
                continue
            }
            switch try TrackedUserStore.markDirty(user, nid: nid, in: &txn) {
            case .marked: marked += 1
            case .notTracked: break
            }
        }
        if marked > 0 {
            try requestQueries(in: &txn)
        }
        return marked
    }

    /// How long a list read is enough for a person the sync's changed list names again with one of their membership
    /// events: one read a minute, however many syncs name them so (a server may name a person in every sync that carries
    /// one of their membership events, a display name change included, the owner's report of 2026-11-17 06:01).
    package static let restAfterAnswer: Int64 = 60_000

    /// Marks the lists of tracked users among `users`, named in a sync's `device_lists.changed`, dirty, and reads them at
    /// once, unless every one of them is a user one of the same response's membership events is about (`explained`) and
    /// was answered within `restAfterAnswer` of `now`: a server may name a user for such an event alone, so those reads are
    /// held back, and the next batch past the minute reads them (`readHeldBack`). A user named with no membership event of
    /// theirs, a device added, removed or signed, is read at once. The dirty mark is made either way, so a send or a late
    /// share that needs such a list reads it at once (`DeviceListReadiness`); only the background read waits.
    @discardableResult
    package func markChanged(
        _ users: [UserId], explained: Set<UserId>, now: Knowledge<ServerInstant>, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> Int {
        var marked = 0
        var due = false
        for user in users {
            guard case .interned(let nid) = try txn.lookup(user) else {
                continue
            }
            let answered: ListValidation =
                switch try TrackedUserStore.user(nid, in: txn) {
                case .found(let record): record.validation
                case .confirmedAbsent: .never
                }
            switch try TrackedUserStore.markDirty(user, nid: nid, in: &txn) {
            case .marked:
                marked += 1
                due = due || !explained.contains(user) || !Self.restsAfter(answered, now: now)
            case .notTracked:
                break
            }
        }
        if due {
            try requestQueries(in: &txn)
        }
        return marked
    }

    /// Reads the lists whose read `markChanged` held back once one of them is past `restAfterAnswer` at `now`.
    package func readHeldBack(now: Knowledge<ServerInstant>, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .known(let now) = now, !(try txn.query(TrackedUserSQL.hasHeldBackQueriesDue, now.milliseconds - Self.restAfterAnswer)).isEmpty else {
            return
        }
        try requestQueries(in: &txn)
    }

    /// Whether a list answered at `answered` is still within `restAfterAnswer` at `now`; an undated answer or an unknown
    /// time is not, so it is read at once.
    static func restsAfter(_ answered: ListValidation, now: Knowledge<ServerInstant>) -> Bool {
        guard case .at(let at) = answered, case .known(let now) = now else {
            return false
        }
        return now.milliseconds - at.milliseconds < restAfterAnswer
    }

    /// Stops following `users` (`device_lists.left`) and forgets the devices their server listed wrongly.
    package func untrack(_ users: [UserId], in txn: inout WriteTransaction) throws(StoreFailure) {
        for user in users {
            guard case .interned(let nid) = try txn.lookup(user) else {
                continue
            }
            try TrackedUserStore.untrack(user, nid: nid, in: &txn)
            try WrongListingStore.forget(user, nid: nid, in: &txn)
        }
    }

    /// Continuity was lost: every tracked list is dirty at once (EI 1.14, DC 6.8).
    package func markAllDirty(in txn: inout WriteTransaction) throws(StoreFailure) {
        try TrackedUserStore.markAllDirty(in: &txn)
        try requestQueries(in: &txn)
    }

    /// A stream restarted from scratch while `previous` was the last committed token: asks the server which
    /// users changed in between (`GET /keys/changes`), falling back to marking everyone dirty (EI 1.14). No DC
    /// path produces such a batch today (CR-W4-7); this is the contract a producer relies on.
    package func changes(since previous: SyncToken, until next: SyncToken, in txn: inout WriteTransaction) throws(StoreFailure) {
        _ = try creator.insert(
            NewIntent<QueryKeysKind>(
                id: IntentID.random(), payload: QueryKeysPayload(phase: .changesSince(from: previous, to: next)),
                key: Self.changesKey(since: previous, until: next), source: .internalWork, dependencies: [],
                trace: TraceID.random()),
            in: &txn)
    }

    /// The idempotency key of the `/keys/changes` intent for one gap, so a re-applied batch asks once and the
    /// intent can be found by the gap it covers.
    package static func changesKey(since previous: SyncToken, until next: SyncToken) -> IdempotencyKey {
        IdempotencyKey(kind: QueryKeysKind.id, naturalText: "changes|\(previous.rawValue)|\(next.rawValue)")
    }

    /// Makes sure the query loop is live.
    package func requestQueries(in txn: inout WriteTransaction) throws(StoreFailure) {
        _ = try queryLoop(in: &txn)
    }

    /// The live query loop, created when none is live: work that needs a list the loop is about to fetch depends on
    /// it with `mustAttemptFirst` and runs after the loop's next answer (a share's late keys, a history bundle's
    /// notices).
    package func queryLoop(in txn: inout WriteTransaction) throws(StoreFailure) -> IntentID {
        let insertion = try creator.insert(
            NewIntent<QueryKeysKind>(
                id: IntentID.random(), payload: QueryKeysPayload(phase: .idle), key: Self.loopKey, source: .internalWork,
                dependencies: [], trace: TraceID.random()),
            in: &txn)
        switch insertion {
        case .inserted(let id), .alreadyLive(let id), .alreadyPresent(let id): return id
        }
    }

    /// The idempotency key of the one query loop.
    package static let loopKey = IdempotencyKey(kind: QueryKeysKind.id, naturalText: "lists")
}

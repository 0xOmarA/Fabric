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

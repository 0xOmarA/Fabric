package import FabricCore
package import FabricStore

/// The repository of `tracked_user` (EI 1.5, 1.14): which users' device lists Fabric follows, how current each
/// list is, and the dirty generation that makes overlapping queries safe.
///
/// Every write marks `trust` for the user (or the account for bulk marks): presentation shows device lists
/// and trust from it, and an intent awaiting a fresh list re-checks on it.
///
/// ```swift
/// _ = try TrackedUserStore.track(bob, nid: bobNid, in: &txn)            // joined an encrypted room
/// let batch = try TrackedUserStore.pendingQueries(limit: 250, in: txn)   // the next /keys/query
/// ```
package enum TrackedUserStore {
    /// The row of `user`.
    package static func user<Source: CryptoStateSource & ~Copyable>(
        _ user: UserNid, in source: borrowing Source
    ) throws(StoreFailure) -> TrackedUserLookup {
        guard let row = try source.query(TrackedUserQuery.byUser, user).first else {
            return .confirmedAbsent
        }
        return .found(row.record)
    }

    /// Starts following `user`'s list: a new user is `neverQueried`; a user who was untracked becomes `dirty`,
    /// because changes while untracked were not followed; a tracked user is left alone, so a re-applied state
    /// part or a repeated join creates no work (EI 1.14).
    package static func track(_ user: UserId, nid: UserNid, in txn: inout WriteTransaction) throws(StoreFailure)
        -> TrackingChange
    {
        switch try Self.user(nid, in: txn) {
        case .confirmedAbsent:
            try txn.execute(TrackedUserWrite.insert, nid, effect: .changes([.trust: [.user(user)]]))
            return .started
        case .found(let record):
            switch record.tracking {
            case .tracked:
                return .alreadyTracked
            case .untracked:
                try txn.execute(TrackedUserWrite.resume, nid, effect: .changes([.trust: [.user(user)]]))
                return .resumed
            }
        }
    }

    /// Marks a tracked user's list dirty and advances its generation; `neverQueried` stays `neverQueried` (it
    /// is queried either way). An untracked or unknown user changes nothing.
    package static func markDirty(_ user: UserId, nid: UserNid, in txn: inout WriteTransaction) throws(StoreFailure)
        -> DirtyMark
    {
        guard case .found(let record) = try Self.user(nid, in: txn), case .tracked = record.tracking else {
            return .notTracked
        }
        try txn.execute(TrackedUserWrite.markDirty, nid, effect: .changes([.trust: [.user(user)]]))
        return .marked
    }

    /// Marks every tracked user's list dirty (continuity lost, EI 1.14, DC 6.8).
    package static func markAllDirty(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(TrackedUserBulkWrite.markAllDirty, NoBindings(), effect: .changes([.trust: [.account]]))
    }

    /// Stops following `user` (`device_lists.left`); stored devices stay for attribution.
    package static func untrack(_ user: UserId, nid: UserNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(TrackedUserWrite.untrack, nid, effect: .changes([.trust: [.user(user)]]))
    }

    /// Up to `limit` tracked users whose lists need a query (`neverQueried` or `dirty`), with their generation
    /// now, in user order.
    package static func pendingQueries<Source: CryptoStateSource & ~Copyable>(
        limit: Int64, in source: borrowing Source
    ) throws(StoreFailure) -> [PendingQuery] {
        try source.query(PendingQueryQuery.batch, limit)
    }

    /// Whether any tracked user's list still needs a query.
    package static func queryDemand<Source: CryptoStateSource & ~Copyable>(
        in source: borrowing Source
    ) throws(StoreFailure) -> QueryDemand {
        try source.query(PendingQueryProbe.any, NoBindings()).isEmpty ? .none : .pending
    }

    /// Records an applied query: the user becomes `fresh` at this commit only if no dirty mark arrived since
    /// the query was issued; otherwise it stays dirty for the next query (EI 1.14).
    package static func recordQueried(
        _ query: PendingQuery, validation: ListValidation, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> QueryApplication {
        guard case .found(let record) = try Self.user(query.nid, in: txn), record.generation == query.generation else {
            return .stillDirty
        }
        let validatedAt: Int64? =
            switch validation {
            case .never: nil
            case .at(let instant): instant.milliseconds
            }
        try txn.execute(
            TrackedUserFreshWrite.fresh, Parameters(query.generation.value, validatedAt, query.nid),
            effect: .changes([.trust: [.user(query.user)]]))
        return .fresh
    }

    /// Records that the server could not answer for the user (its server is in `failures`): one more
    /// consecutive failure, and `failing` unless a newer dirty mark asks for another query anyway.
    package static func recordFailure(_ query: PendingQuery, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(
            TrackedUserFailureWrite.failure, Parameters(query.generation.value, query.nid),
            effect: .changes([.trust: [.user(query.user)]]))
    }
}

/// What a transaction knows about one user's tracking.
package enum TrackedUserLookup: Sendable, Equatable {
    /// The user has a row.
    case found(TrackedUserRecord)
    /// The user was never tracked.
    case confirmedAbsent
}

/// One `tracked_user` row.
package struct TrackedUserRecord: Sendable, Equatable {
    /// The user.
    package let nid: UserNid
    /// Whether the list is followed.
    package let tracking: Tracking
    /// How current the list is.
    package let listState: DeviceListState
    /// The dirty generation.
    package let generation: DirtyGeneration
    /// The dirty generation the last applied query covered (`applied_gen`): an answer to an older query must not
    /// overwrite the list it made fresh (EI 1.14).
    package let applied: AppliedListGeneration
    /// When the server last confirmed the list.
    package let validation: ListValidation
    /// The queries in a row whose answer named the user's server in `failures` (`tracked_user.failures`), kept while the
    /// list is marked dirty again and cleared when a query answers for it.
    package var consecutiveFailures: Int64 = 0
}

/// Which dirty generation the last query that made a user's list fresh covered (`tracked_user.applied_gen`), so
/// an answer that completes after a newer one is told apart from one merely overtaken by a dirty mark (EI 1.14).
package enum AppliedListGeneration: Sendable, Equatable {
    /// No query has made the list fresh yet.
    case neverApplied
    /// The last query that made the list fresh was issued at this generation.
    case covering(DirtyGeneration)
}

/// What `track` did.
package enum TrackingChange: Sendable, Equatable {
    /// The user is new and needs a first query.
    case started
    /// The user was untracked and is followed again, dirty.
    case resumed
    /// The user was already tracked.
    case alreadyTracked
}

/// What `markDirty` did.
package enum DirtyMark: Sendable, Equatable {
    /// The list is dirty with a new generation.
    case marked
    /// The user is not tracked; nothing changed.
    case notTracked
}

/// Whether any list waits for a query.
package enum QueryDemand: Sendable, Equatable {
    /// At least one tracked user needs a query.
    case pending
    /// None does.
    case none
}

/// What applying a query did to one user.
package enum QueryApplication: Sendable, Equatable {
    /// The list is fresh as of this commit.
    case fresh
    /// A dirty mark arrived after the query was issued: the list stays dirty.
    case stillDirty
}

/// A user whose list a query covers, with the generation at issue.
package struct PendingQuery: Sendable, Hashable, SQLRowDecodable {
    /// The user's integer.
    package let nid: UserNid
    /// The user.
    package let user: UserId
    /// `dirty_gen` when the query was prepared.
    package let generation: DirtyGeneration

    /// A pending query from its parts.
    package init(nid: UserNid, user: UserId, generation: DirtyGeneration) {
        self.nid = nid
        self.user = user
        self.generation = generation
    }

    /// Decodes `user_nid, user_id, dirty_gen`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        nid = try row.userNid(0)
        let text = try row.text(1)
        do {
            user = try UserId(text)
        } catch {
            throw row.failure(1, .outOfRange)
        }
        let raw = try row.int64(2)
        do {
            generation = try DirtyGeneration(raw)
        } catch {
            throw row.failure(2, .outOfRange)
        }
    }
}

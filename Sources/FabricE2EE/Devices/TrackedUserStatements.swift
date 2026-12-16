internal import FabricCore
internal import FabricStore

/// One `tracked_user` row, as `TrackedUserStore` reads it.
struct TrackedUserRow: SQLRowDecodable, Sendable {
    /// The decoded row.
    let record: TrackedUserRecord

    /// Decodes `user_nid, tracking, list_state, dirty_gen, fresh_seq, validated_at, failures, applied_gen`; a `fresh`
    /// state without its commit is `corruptRow`, although the table's `CHECK` already refuses one.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let nid = try row.userNid(0)
        let tracking = try row.code(Tracking.self, 1)
        let code = try row.code(DeviceListStateCode.self, 2)
        let rawGeneration = try row.int64(3)
        let freshSeq = try row.optionalInt64(4)
        let validatedAt = try row.optionalInt64(5)
        let failures = try row.count(6)
        let rawApplied = try row.optionalInt64(7)
        let generation: DirtyGeneration
        let applied: AppliedListGeneration
        do {
            generation = try DirtyGeneration(rawGeneration)
        } catch {
            throw row.failure(3, .outOfRange)
        }
        switch rawApplied {
        case .none:
            applied = .neverApplied
        case .some(let raw):
            do {
                applied = .covering(try DirtyGeneration(raw))
            } catch {
                throw row.failure(7, .outOfRange)
            }
        }
        let state: DeviceListState
        switch (code, freshSeq) {
        case (.neverQueried, _):
            state = .neverQueried
        case (.dirty, _):
            state = .dirty
        case (.failing, _):
            state = .failing(consecutiveFailures: failures)
        case (.fresh, .some(let seq)):
            do {
                state = .fresh(asOf: try CommitSeq(seq))
            } catch {
                throw row.failure(4, .outOfRange)
            }
        case (.fresh, .none):
            throw row.failure(2, .outOfRange)
        }
        record = TrackedUserRecord(
            nid: nid, tracking: tracking, listState: state, generation: generation, applied: applied,
            validation: validatedAt.map { .at(ServerInstant(milliseconds: $0)) } ?? .never, consecutiveFailures: failures)
    }
}

/// Reads one user's row.
/// Runs per to-device sender and per membership change.
enum TrackedUserQuery: StoreQuery, E2EEStatement, HotStatement {
    /// By user.
    case byUser

    /// The user.
    typealias Bindings = UserNid
    /// The row.
    typealias Row = TrackedUserRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT user_nid, tracking, list_state, dirty_gen, fresh_seq, validated_at, failures, applied_gen
        FROM tracked_user WHERE user_nid = ?
        """
    }
}

/// Reads the users a query should cover.
enum PendingQueryQuery: StoreQuery, E2EEStatement {
    /// Up to the bound limit, in user order.
    case batch

    /// The limit.
    typealias Bindings = Int64
    /// The users.
    typealias Row = PendingQuery

    /// The SQL.
    var sql: StaticString {
        """
        SELECT t.user_nid, u.user_id, t.dirty_gen FROM tracked_user t JOIN user_ref u ON u.user_nid = t.user_nid
        WHERE t.tracking = 1 AND t.list_state IN (1, 3) ORDER BY t.user_nid LIMIT ?
        """
    }
}

/// Whether any user waits for a query.
enum PendingQueryProbe: StoreQuery, E2EEStatement {
    /// One pending user, if any.
    case any

    /// No parameters.
    typealias Bindings = NoBindings
    /// The user.
    typealias Row = PendingQuery

    /// The SQL.
    var sql: StaticString {
        """
        SELECT t.user_nid, u.user_id, t.dirty_gen FROM tracked_user t JOIN user_ref u ON u.user_nid = t.user_nid
        WHERE t.tracking = 1 AND t.list_state IN (1, 3) LIMIT 1
        """
    }
}

/// Writes of one user's row.
enum TrackedUserWrite: E2EEStatement {
    /// A new tracked user, never queried.
    case insert
    /// An untracked user followed again, dirty.
    case resume
    /// One user dirty.
    case markDirty
    /// One user untracked.
    case untrack

    /// The user.
    typealias Bindings = UserNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .insert:
            """
            INSERT INTO tracked_user (user_nid, tracking, list_state, dirty_gen, applied_gen, fresh_seq, validated_at, failures)
            VALUES (?, 1, 1, 0, NULL, NULL, NULL, 0)
            """
        case .resume:
            "UPDATE tracked_user SET tracking = 1, list_state = 3, dirty_gen = dirty_gen + 1 WHERE user_nid = ?"
        case .markDirty:
            """
            UPDATE tracked_user SET dirty_gen = dirty_gen + 1, list_state = CASE list_state WHEN 1 THEN 1 ELSE 3 END
            WHERE user_nid = ? AND tracking = 1
            """
        case .untrack:
            "UPDATE tracked_user SET tracking = 2 WHERE user_nid = ?"
        }
    }
}

/// Marks every tracked user dirty.
enum TrackedUserBulkWrite: E2EEStatement {
    /// Every tracked user.
    case markAllDirty

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE tracked_user SET dirty_gen = dirty_gen + 1, list_state = CASE list_state WHEN 1 THEN 1 ELSE 3 END
        WHERE tracking = 1
        """
    }
}

/// Records an applied query.
enum TrackedUserFreshWrite: E2EEStatement {
    /// Fresh at this commit if the generation is unchanged.
    case fresh

    /// The generation at issue, the server instant (or nothing) and the user.
    typealias Bindings = Parameters<Int64, Int64?, UserNid>

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE tracked_user
        SET list_state = 2, applied_gen = ?1, fresh_seq = (SELECT commit_seq + 1 FROM store_meta WHERE id = 1),
            validated_at = coalesce(?2, validated_at), failures = 0
        WHERE user_nid = ?3 AND dirty_gen = ?1
        """
    }
}

/// Records a failed query.
enum TrackedUserFailureWrite: E2EEStatement {
    /// One more failure.
    case failure

    /// The generation at issue and the user.
    typealias Bindings = Parameters<Int64, UserNid>

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE tracked_user
        SET failures = failures + 1, list_state = CASE WHEN dirty_gen = ?1 THEN 4 ELSE 3 END
        WHERE user_nid = ?2
        """
    }
}

/// Whether a list the sync's changed list marked dirty, and whose read was held back, is now due: a tracked dirty list,
/// not failing, last answered at or before the given time (or never dated).
enum HeldBackQueryProbe: StoreQuery, E2EEStatement {
    /// One such user, if any.
    case due

    /// The time at or before which an answer is old enough, ServerInstant ms.
    typealias Bindings = Int64
    /// The user.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT user_nid FROM tracked_user
        WHERE tracking = 1 AND list_state = 3 AND failures = 0 AND (validated_at IS NULL OR validated_at <= ?1) LIMIT 1
        """
    }
}


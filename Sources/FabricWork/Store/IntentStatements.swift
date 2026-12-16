internal import FabricCore
internal import FabricStore

/// Reads intent headers (every column but the sealed payload).
enum IntentHeaderQuery {
    /// Every row that is pending, awaiting observation, parked or failed: the rows that occupy a lane.
    static let live: some StoreQuery<NoBindings, IntentHeader> = WorkModule.query(
        """
        SELECT intent_id, kind, idempotency_key, lane, lane_seq, state, step, payload_version, attempts,
               park_reason, terminal_reason, created_commit, trace
        FROM intent WHERE state IN (1, 2, 3, 5) ORDER BY created_commit, intent_id
        """
    )
}

/// Reads one intent's header and sealed payload.
enum IntentRecordQuery {
    /// Binds the intent ID.
    static let byID: some StoreQuery<[UInt8], IntentRecord> = WorkModule.query(
        """
        SELECT intent_id, kind, idempotency_key, lane, lane_seq, state, step, payload_version, attempts,
               park_reason, terminal_reason, created_commit, trace, payload
        FROM intent WHERE intent_id = ?
        """
    )
}

/// Finds the live row holding an idempotency key.
enum IntentLiveKeyQuery {
    /// Rows with the key that are neither failed nor cancelled (the `intent_live_key` index).
    /// Binds the key bytes.
    static let holder: some StoreQuery<[UInt8], [UInt8]> = WorkModule.query(
        "SELECT intent_id FROM intent WHERE idempotency_key = ? AND state NOT IN (5, 6)"
    )
}

/// The highest lane position in use.
enum IntentLaneTailQuery {
    /// The highest `lane_seq` of a lane; no row when the lane is empty.
    /// Binds the stored lane text.
    static let tail: some StoreQuery<String, Int64> = WorkModule.query(
        "SELECT lane_seq FROM intent WHERE lane = ? ORDER BY lane_seq DESC LIMIT 1"
    )
}

/// Finds a live row ahead of a position in a serial lane (the `intent_lane_order` index).
enum IntentLaneAheadQuery {
    /// A pending, awaiting, parked or failed row of the lane with a lower `lane_seq`; no row when the position heads it.
    /// Binds the stored lane text and the position.
    /// The ahead row's intent ID.
    static let ahead: some StoreQuery<Parameters<String, Int64>, [UInt8]> = WorkModule.query(
        "SELECT intent_id FROM intent WHERE lane = ? AND lane_seq < ? AND state IN (1, 2, 3, 5) LIMIT 1"
    )
}

/// Inserts a new intent; `created_commit` is the commit this transaction will be.
enum IntentInsertStatement {
    /// ID, kind, key, lane, lane position, state, step, payload version, sealed payload, park reason, trace.
    static let insert: some StoreStatement<Parameters<
        [UInt8], String, [UInt8], String?, Int64?, IntentState, String, Int64, SealedBlob, String?, TraceID
    >> = WorkModule.statement(
        """
        INSERT INTO intent (intent_id, kind, idempotency_key, lane, lane_seq, state, step, payload_version, payload,
                            attempts, park_reason, created_commit, trace)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1), ?)
        """
    )
}

/// Moves an intent to its next step with a new payload, clearing attempts and reasons.
enum IntentAdvanceStatement {
    /// State (pending or awaiting observation), step, payload version, sealed payload, intent ID.
    static let advance: some StoreStatement<Parameters<IntentState, String, Int64, SealedBlob, [UInt8]>> = WorkModule.statement(
        """
        UPDATE intent SET state = ?, step = ?, payload_version = ?, payload = ?, attempts = 0, last_failure = NULL,
                          park_reason = NULL, terminal_reason = NULL
        WHERE intent_id = ?
        """
    )
}

/// Parks an intent with its reason.
enum IntentParkStatement {
    /// Stored park reason, intent ID.
    static let park: some StoreStatement<Parameters<String, [UInt8]>> = WorkModule.statement(
        "UPDATE intent SET state = 3, park_reason = ?, terminal_reason = NULL WHERE intent_id = ?"
    )
}

/// Fails an intent for good with its reason.
enum IntentFailStatement {
    /// Stored terminal reason, intent ID.
    static let fail: some StoreStatement<Parameters<String, [UInt8]>> = WorkModule.statement(
        "UPDATE intent SET state = 5, terminal_reason = ?, park_reason = NULL WHERE intent_id = ?"
    )
}

/// Changes only the state of an intent: succeeded kept for display, or back to pending.
enum IntentStateStatement: WorkStatement {
    /// Kept with state succeeded.
    case succeeded
    /// Back to pending at its current step (an observation that read back absent).
    case pending
    /// Reopened by the user: pending, attempts and reasons cleared.
    case reopen

    /// The intent ID.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .succeeded:
            "UPDATE intent SET state = 4, park_reason = NULL, terminal_reason = NULL WHERE intent_id = ?"
        case .pending:
            "UPDATE intent SET state = 1, park_reason = NULL, terminal_reason = NULL WHERE intent_id = ?"
        case .reopen:
            """
            UPDATE intent SET state = 1, attempts = 0, last_failure = NULL, park_reason = NULL, terminal_reason = NULL
            WHERE intent_id = ?
            """
        }
    }
}

/// Rewrites an intent's payload in place (an edit before any bytes are frozen, backbone 4.4).
enum IntentPayloadStatement {
    /// Payload version, sealed payload, intent ID.
    static let rewrite: some StoreStatement<Parameters<Int64, SealedBlob, [UInt8]>> = WorkModule.statement(
        "UPDATE intent SET payload_version = ?, payload = ? WHERE intent_id = ?"
    )
}

/// Records a failed attempt: the attempt count, the failure class and the step to resume at.
enum IntentAttemptStatement {
    /// Attempts, failure class name, step, intent ID.
    static let record: some StoreStatement<Parameters<Int64, String, String, [UInt8]>> = WorkModule.statement(
        "UPDATE intent SET attempts = ?, last_failure = ?, step = ? WHERE intent_id = ?"
    )
}

/// Deletes one intent row or resets its attempts.
enum IntentRowStatement: WorkStatement {
    /// Deletes the row.
    case delete
    /// Resets the attempt count (path recovery, wake, acquisition; at most once per minute, backbone 4.6).
    case resetAttempts

    /// The intent ID.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .delete: "DELETE FROM intent WHERE intent_id = ?"
        case .resetAttempts: "UPDATE intent SET attempts = 0 WHERE intent_id = ?"
        }
    }
}

/// Inserts a dependency row.
enum DependencyInsertStatement {
    /// Dependent, dependency, kind.
    static let insert: some StoreStatement<Parameters<[UInt8], [UInt8], DependencyKind>> = WorkModule.statement(
        "INSERT INTO intent_dependency (intent_id, depends_on, kind) VALUES (?, ?, ?) ON CONFLICT DO NOTHING"
    )
}

/// Deletes dependency rows.
enum DependencyDeleteStatement: WorkStatement {
    /// Every row that waits for an intent.
    case onTarget
    /// Every row of an intent's own waits.
    case ofDependent

    /// The intent ID.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .onTarget: "DELETE FROM intent_dependency WHERE depends_on = ?"
        case .ofDependent: "DELETE FROM intent_dependency WHERE intent_id = ?"
        }
    }
}

/// Deletes the rows of one dependency kind that wait for an intent.
enum DependencyDeleteKindStatement {
    /// Dependency, kind.
    static let onTarget: some StoreStatement<Parameters<[UInt8], DependencyKind>> = WorkModule.statement(
        "DELETE FROM intent_dependency WHERE depends_on = ? AND kind = ?"
    )
}

/// Reads every dependency row.
enum DependencyAllQuery {
    /// All rows.
    static let all: some StoreQuery<NoBindings, DependencyRow> = WorkModule.query(
        "SELECT intent_id, depends_on, kind FROM intent_dependency"
    )
}

/// Reads the rows that wait for one intent.
enum DependentsQuery {
    /// Binds the dependency's ID.
    static let of: some StoreQuery<[UInt8], DependencyRow> = WorkModule.query(
        "SELECT intent_id, depends_on, kind FROM intent_dependency WHERE depends_on = ?"
    )
}

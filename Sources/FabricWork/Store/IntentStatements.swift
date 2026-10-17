internal import FabricCore
internal import FabricStore

/// Reads intent headers (every column but the sealed payload).
enum IntentHeaderQuery: StoreQuery {
    /// Every row that is pending, awaiting observation, parked or failed: the rows that occupy a lane.
    case live

    /// No parameters.
    typealias Bindings = NoBindings
    /// One header.
    typealias Row = IntentHeader

    /// The SQL.
    var sql: StaticString {
        """
        SELECT intent_id, kind, idempotency_key, lane, lane_seq, state, step, payload_version, attempts,
               park_reason, terminal_reason, created_commit, trace
        FROM intent WHERE state IN (1, 2, 3, 5) ORDER BY created_commit, intent_id
        """
    }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Reads one intent's header and sealed payload.
enum IntentRecordQuery: StoreQuery {
    /// By intent ID.
    case byID

    /// The intent ID.
    typealias Bindings = [UInt8]
    /// One record.
    typealias Row = IntentRecord

    /// The SQL.
    var sql: StaticString {
        """
        SELECT intent_id, kind, idempotency_key, lane, lane_seq, state, step, payload_version, attempts,
               park_reason, terminal_reason, created_commit, trace, payload
        FROM intent WHERE intent_id = ?
        """
    }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Finds the live row holding an idempotency key.
enum IntentLiveKeyQuery: StoreQuery {
    /// Rows with the key that are neither failed nor cancelled (the `intent_live_key` index).
    case holder

    /// The key bytes.
    typealias Bindings = [UInt8]
    /// The holder's intent ID.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE idempotency_key = ? AND state NOT IN (5, 6)" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// The highest lane position in use.
enum IntentLaneTailQuery: StoreQuery {
    /// The highest `lane_seq` of a lane; no row when the lane is empty.
    case tail

    /// The stored lane text.
    typealias Bindings = String
    /// The position.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT lane_seq FROM intent WHERE lane = ? ORDER BY lane_seq DESC LIMIT 1" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Finds a live row ahead of a position in a serial lane (the `intent_lane_order` index).
enum IntentLaneAheadQuery: StoreQuery {
    /// A pending, awaiting, parked or failed row of the lane with a lower `lane_seq`; no row when the position heads it.
    case ahead

    /// The stored lane text and the position.
    typealias Bindings = Parameters<String, Int64>
    /// The ahead row's intent ID.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE lane = ? AND lane_seq < ? AND state IN (1, 2, 3, 5) LIMIT 1" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Inserts a new intent; `created_commit` is the commit this transaction will be.
enum IntentInsertStatement: StoreStatement {
    /// The insert.
    case insert

    /// ID, kind, key, lane, lane position, state, step, payload version, sealed payload, park reason, trace.
    typealias Bindings = Parameters<
        [UInt8], String, [UInt8], String?, Int64?, IntentState, String, Int64, SealedBlob, String?, TraceID
    >

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO intent (intent_id, kind, idempotency_key, lane, lane_seq, state, step, payload_version, payload,
                            attempts, park_reason, created_commit, trace)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1), ?)
        """
    }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Moves an intent to its next step with a new payload, clearing attempts and reasons.
enum IntentAdvanceStatement: StoreStatement {
    /// The update.
    case advance

    /// State (pending or awaiting observation), step, payload version, sealed payload, intent ID.
    typealias Bindings = Parameters<IntentState, String, Int64, SealedBlob, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE intent SET state = ?, step = ?, payload_version = ?, payload = ?, attempts = 0, last_failure = NULL,
                          park_reason = NULL, terminal_reason = NULL
        WHERE intent_id = ?
        """
    }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Parks an intent with its reason.
enum IntentParkStatement: StoreStatement {
    /// The update.
    case park

    /// Stored park reason, intent ID.
    typealias Bindings = Parameters<String, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        "UPDATE intent SET state = 3, park_reason = ?, terminal_reason = NULL WHERE intent_id = ?"
    }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Fails an intent for good with its reason.
enum IntentFailStatement: StoreStatement {
    /// The update.
    case fail

    /// Stored terminal reason, intent ID.
    typealias Bindings = Parameters<String, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        "UPDATE intent SET state = 5, terminal_reason = ?, park_reason = NULL WHERE intent_id = ?"
    }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Changes only the state of an intent: succeeded kept for display, or back to pending.
enum IntentStateStatement: StoreStatement {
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
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Rewrites an intent's payload in place (an edit before any bytes are frozen, backbone 4.4).
enum IntentPayloadStatement: StoreStatement {
    /// The update.
    case rewrite

    /// Payload version, sealed payload, intent ID.
    typealias Bindings = Parameters<Int64, SealedBlob, [UInt8]>

    /// The SQL.
    var sql: StaticString { "UPDATE intent SET payload_version = ?, payload = ? WHERE intent_id = ?" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Records a failed attempt: the attempt count, the failure class and the step to resume at.
enum IntentAttemptStatement: StoreStatement {
    /// The update.
    case record

    /// Attempts, failure class name, step, intent ID.
    typealias Bindings = Parameters<Int64, String, String, [UInt8]>

    /// The SQL.
    var sql: StaticString { "UPDATE intent SET attempts = ?, last_failure = ?, step = ? WHERE intent_id = ?" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Deletes one intent row or resets its attempts.
enum IntentRowStatement: StoreStatement {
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
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Inserts a dependency row.
enum DependencyInsertStatement: StoreStatement {
    /// The insert.
    case insert

    /// Dependent, dependency, kind.
    typealias Bindings = Parameters<[UInt8], [UInt8], DependencyKind>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO intent_dependency (intent_id, depends_on, kind) VALUES (?, ?, ?) ON CONFLICT DO NOTHING"
    }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Deletes dependency rows.
enum DependencyDeleteStatement: StoreStatement {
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
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Deletes the rows of one dependency kind that wait for an intent.
enum DependencyDeleteKindStatement: StoreStatement {
    /// The delete.
    case onTarget

    /// Dependency, kind.
    typealias Bindings = Parameters<[UInt8], DependencyKind>

    /// The SQL.
    var sql: StaticString { "DELETE FROM intent_dependency WHERE depends_on = ? AND kind = ?" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Reads every dependency row.
enum DependencyAllQuery: StoreQuery {
    /// All rows.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One row.
    typealias Row = DependencyRow

    /// The SQL.
    var sql: StaticString { "SELECT intent_id, depends_on, kind FROM intent_dependency" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Reads the rows that wait for one intent.
enum DependentsQuery: StoreQuery {
    /// By dependency.
    case of

    /// The dependency's ID.
    typealias Bindings = [UInt8]
    /// One row.
    typealias Row = DependencyRow

    /// The SQL.
    var sql: StaticString { "SELECT intent_id, depends_on, kind FROM intent_dependency WHERE depends_on = ?" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

internal import FabricCore
internal import FabricNotify
internal import FabricStore
internal import Foundation
internal import os

/// The catch-up columns of an account row.
struct CatchUpRow: Sendable, SQLRowDecodable {
    /// The position digest.
    let position: [UInt8]?
    /// The build.
    let build: [UInt8]?
    /// The count.
    let starts: Int64

    /// Decodes `catch_up_position, catch_up_build, catch_up_starts`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        position = try row.optionalBlob(0)
        build = try row.optionalBlob(1)
        starts = try row.int64(2)
    }
}

/// Writes of `agent_file`.
enum AgentFileStatement: StoreStatement {
    /// Inserts the file's identity unless it exists.
    case insertIfMissing

    /// The 16 bytes.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString { "INSERT INTO agent_file (id, file_id) VALUES (1, ?) ON CONFLICT (id) DO NOTHING" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Reads of `agent_file`.
enum AgentFileQuery: StoreQuery {
    /// The identity.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT file_id FROM agent_file WHERE id = 1" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Writes of `agent_status`.
enum AgentStatusStatement: StoreStatement {
    /// Inserts or replaces the row.
    case upsert

    /// Build, disk build, pid, instance, phase, authorization.
    typealias Bindings = Parameters<[UInt8], [UInt8], Int64, [UInt8], Int64, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO agent_status (id, build_id, disk_build_id, pid, instance_id, phase, authorization) VALUES (1, ?, ?, ?, ?, ?, ?)
        ON CONFLICT (id) DO UPDATE SET build_id = excluded.build_id, disk_build_id = excluded.disk_build_id, pid = excluded.pid,
          instance_id = excluded.instance_id, phase = excluded.phase, authorization = excluded.authorization
        """
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Reads of `agent_status`.
enum AgentStatusQuery: StoreQuery {
    /// The row.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = AgentStatusRow

    /// The SQL.
    var sql: StaticString { "SELECT build_id, disk_build_id, pid, instance_id, phase, authorization FROM agent_status WHERE id = 1" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Writes of `agent_account` keyed by the account alone.
enum AgentAccountKeyStatement: StoreStatement {
    /// Creates the account's row as observing and healthy unless it exists.
    case ensure
    /// Clears the catch-up columns.
    case clearCatchUp
    /// Bumps the yield liveness.
    case bumpLiveness

    /// The account key bytes.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .ensure:
            "INSERT INTO agent_account (account_key, ownership, health) VALUES (?, 1, 1) ON CONFLICT (account_key) DO NOTHING"
        case .clearCatchUp:
            "UPDATE agent_account SET catch_up_position = NULL, catch_up_build = NULL, catch_up_starts = 0 WHERE account_key = ?"
        case .bumpLiveness:
            "UPDATE agent_account SET yield_liveness = yield_liveness + 1 WHERE account_key = ?"
        }
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Sets an account's catch-up columns.
enum AgentCatchUpStatement: StoreStatement {
    /// The update.
    case set

    /// Position, build, count, account key.
    typealias Bindings = Parameters<[UInt8], [UInt8], Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString { "UPDATE agent_account SET catch_up_position = ?, catch_up_build = ?, catch_up_starts = ? WHERE account_key = ?" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Sets an account's ownership and health; a row that already holds them is left untouched (no row changes).
enum AgentStateStatement: StoreStatement {
    /// The update.
    case set

    /// Ownership code, health, problem code, account key.
    typealias Bindings = Parameters<Int64, Int64, String?, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE agent_account SET ownership = ?1, health = ?2, problem = ?3
        WHERE account_key = ?4 AND (ownership IS NOT ?1 OR health IS NOT ?2 OR problem IS NOT ?3)
        """
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Reads of the crash-loop count.
enum AgentCatchUpQuery: StoreQuery {
    /// One account's columns.
    case byAccount

    /// The account key bytes.
    typealias Bindings = [UInt8]
    /// The columns.
    typealias Row = CatchUpRow

    /// The SQL.
    var sql: StaticString { "SELECT catch_up_position, catch_up_build, catch_up_starts FROM agent_account WHERE account_key = ?" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Reads of the yield liveness.
enum AgentLivenessQuery: StoreQuery {
    /// One account's counter.
    case byAccount

    /// The account key bytes.
    typealias Bindings = [UInt8]
    /// The counter.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT yield_liveness FROM agent_account WHERE account_key = ?" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Appends an activation request.
enum ActivationAppendStatement: StoreStatement {
    /// The insert.
    case append

    /// The URL text.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "INSERT INTO activation_request (url) VALUES (?)" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Deletes one activation request.
enum ActivationDeleteStatement: StoreStatement {
    /// The delete.
    case one

    /// The sequence number.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "DELETE FROM activation_request WHERE seq = ?" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Deletes every activation request.
enum ActivationDeleteAllStatement: StoreStatement {
    /// The delete.
    case all

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM activation_request" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// The newest activation request's sequence number.
enum ActivationNewestQuery: StoreQuery {
    /// The read.
    case newest

    /// No parameters.
    typealias Bindings = NoBindings
    /// The sequence number.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT seq FROM activation_request ORDER BY seq DESC LIMIT 1" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// The activation requests after a sequence number.
enum ActivationAfterQuery: StoreQuery {
    /// The read.
    case after

    /// The sequence number.
    typealias Bindings = Int64
    /// The request.
    typealias Row = ActivationRow

    /// The SQL.
    var sql: StaticString { "SELECT seq, url FROM activation_request WHERE seq > ? ORDER BY seq" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

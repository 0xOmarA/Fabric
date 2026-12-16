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
enum AgentFileStatement {
    /// Inserts the file's identity unless it exists.
    /// Binds the 16 bytes.
    static let insertIfMissing: some StoreStatement<[UInt8]> = AgentModule.statement(
        "INSERT INTO agent_file (id, file_id) VALUES (1, ?) ON CONFLICT (id) DO NOTHING"
    )
}

/// Reads of `agent_file`.
enum AgentFileQuery {
    /// The identity.
    static let current: some StoreQuery<NoBindings, [UInt8]> = AgentModule.query("SELECT file_id FROM agent_file WHERE id = 1")
}

/// Writes of `agent_status`.
enum AgentStatusStatement {
    /// Inserts or replaces the row.
    /// Build, disk build, pid, instance, phase, authorization.
    static let upsert: some StoreStatement<Parameters<[UInt8], [UInt8], Int64, [UInt8], Int64, Int64>> = AgentModule.statement(
        """
        INSERT INTO agent_status (id, build_id, disk_build_id, pid, instance_id, phase, authorization) VALUES (1, ?, ?, ?, ?, ?, ?)
        ON CONFLICT (id) DO UPDATE SET build_id = excluded.build_id, disk_build_id = excluded.disk_build_id, pid = excluded.pid,
          instance_id = excluded.instance_id, phase = excluded.phase, authorization = excluded.authorization
        """
    )
}

/// Reads of `agent_status`.
enum AgentStatusQuery {
    /// The row.
    static let current: some StoreQuery<NoBindings, AgentStatusRow> = AgentModule.query(
        "SELECT build_id, disk_build_id, pid, instance_id, phase, authorization FROM agent_status WHERE id = 1"
    )
}

/// Writes of `agent_account` keyed by the account alone.
enum AgentAccountKeyStatement: AgentStatement {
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
}

/// Sets an account's catch-up columns.
enum AgentCatchUpStatement {
    /// Position, build, count, account key.
    static let set: some StoreStatement<Parameters<[UInt8], [UInt8], Int64, [UInt8]>> = AgentModule.statement(
        "UPDATE agent_account SET catch_up_position = ?, catch_up_build = ?, catch_up_starts = ? WHERE account_key = ?"
    )
}

/// Sets an account's ownership and health; a row that already holds them is left untouched (no row changes).
enum AgentStateStatement {
    /// Ownership code, health, problem code, account key.
    static let set: some StoreStatement<Parameters<Int64, Int64, String?, [UInt8]>> = AgentModule.statement(
        """
        UPDATE agent_account SET ownership = ?1, health = ?2, problem = ?3
        WHERE account_key = ?4 AND (ownership IS NOT ?1 OR health IS NOT ?2 OR problem IS NOT ?3)
        """
    )
}

/// Reads of the crash-loop count.
enum AgentCatchUpQuery {
    /// One account's columns.
    /// Binds the account key bytes.
    static let byAccount: some StoreQuery<[UInt8], CatchUpRow> = AgentModule.query(
        "SELECT catch_up_position, catch_up_build, catch_up_starts FROM agent_account WHERE account_key = ?"
    )
}

/// Reads of the yield liveness.
enum AgentLivenessQuery {
    /// One account's counter.
    /// Binds the account key bytes.
    static let byAccount: some StoreQuery<[UInt8], Int64> = AgentModule.query(
        "SELECT yield_liveness FROM agent_account WHERE account_key = ?"
    )
}

/// Appends an activation request.
enum ActivationAppendStatement {
    /// Binds the URL text.
    static let append: some StoreStatement<String> = AgentModule.statement("INSERT INTO activation_request (url) VALUES (?)")
}

/// Deletes one activation request.
enum ActivationDeleteStatement {
    /// Binds the sequence number.
    static let one: some StoreStatement<Int64> = AgentModule.statement("DELETE FROM activation_request WHERE seq = ?")
}

/// Deletes every activation request.
enum ActivationDeleteAllStatement {
    /// The delete.
    static let all: some StoreStatement<NoBindings> = AgentModule.statement("DELETE FROM activation_request")
}

/// The newest activation request's sequence number.
enum ActivationNewestQuery {
    /// The sequence number.
    static let newest: some StoreQuery<NoBindings, Int64> = AgentModule.query(
        "SELECT seq FROM activation_request ORDER BY seq DESC LIMIT 1"
    )
}

/// The activation requests after a sequence number.
enum ActivationAfterQuery {
    /// Binds the sequence number.
    static let after: some StoreQuery<Int64, ActivationRow> = AgentModule.query(
        "SELECT seq, url FROM activation_request WHERE seq > ? ORDER BY seq"
    )
}

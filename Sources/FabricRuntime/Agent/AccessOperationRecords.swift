package import FabricCore
package import FabricStore
package import FabricWork

/// The `access_operation` rows of `agent.sqlite` (agent access 4.3, 6.3, CR-W12-105): the index that names the tool
/// and account of each operation the agent started, so `get_operation` knows which tool's `outcome(of:)` rebuilds it.
///
/// The index grants nothing: an operation is answered only for the client its command's origin names, read from the
/// inbox, the import tombstone or the intent, so a damaged or recreated file costs only this index. The agent writes a
/// row before it submits the command (records, then submit), so a row may name a command that never reached the inbox,
/// which then reads as unknown; the newest 4,096 rows are kept, by insertion order, as the account store keeps its agent
/// commands. No row holds a time: no behaviour reads the wall clock (backbone Law 14).
///
/// ```swift
/// try await store.recordAccessOperation(AccessOperationEntry(command: id, account: key, tool: tag))
/// let entry = try await store.accessOperation(id)
/// ```
extension AgentStatusStore {
    /// How many rows are kept.
    package static let retainedAccessOperations = 4_096

    /// Records `entry` and keeps the newest rows, in one transaction; a second record of one command keeps the first.
    package func recordAccessOperation(_ entry: AccessOperationEntry) async throws(StoreFailure) {
        let bindings = Parameters(entry.command.bytes, Array(entry.account.rawValue.utf8), entry.tool.rawValue)
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(AccessOperationStatement.insert, bindings)
            try txn.execute(AccessOperationTrim.keepNewest, Int64(Self.retainedAccessOperations))
        }
    }

    /// The row of `command`, absent when none was written or it was trimmed; a row this build cannot read is absent too.
    package func accessOperation(_ command: CommandID) async throws(StoreFailure) -> AccessOperationEntry? {
        let row = try await database.read { txn throws(StoreFailure) in
            try txn.query(AccessOperationQuery.byID, command.bytes).first
        }
        guard let row, let account = try? AccountKey(String(decoding: row.account, as: UTF8.self)), let tool = try? CommandTag(row.tool) else {
            return nil
        }
        return AccessOperationEntry(command: command, account: account, tool: tool)
    }
}

/// One operation of the index.
package struct AccessOperationEntry: Sendable, Hashable {
    /// The operation's command.
    package let command: CommandID
    /// The account it acts on.
    package let account: AccountKey
    /// The tool that started it.
    package let tool: CommandTag

    /// An entry from its parts.
    package init(command: CommandID, account: AccountKey, tool: CommandTag) {
        self.command = command
        self.account = account
        self.tool = tool
    }
}

/// One `access_operation` row as stored.
struct AccessOperationRow: Sendable, SQLRowDecodable {
    /// `account_key`.
    let account: [UInt8]
    /// `tool`.
    let tool: String

    /// Decodes `account_key, tool`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        account = try row.blob(0)
        tool = try row.text(1)
    }
}

/// Writes of `access_operation`.
enum AccessOperationStatement: StoreStatement {
    /// Inserts one row; a repeated command keeps its first row.
    case insert

    /// Command ID, account key, tool.
    typealias Bindings = Parameters<[UInt8], [UInt8], String>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO access_operation (operation_id, account_key, tool) VALUES (?, ?, ?) ON CONFLICT (operation_id) DO NOTHING"
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Keeps only the newest `access_operation` rows.
enum AccessOperationTrim: StoreStatement {
    /// Deletes all but the newest rows.
    case keepNewest

    /// How many are kept.
    typealias Bindings = Int64

    /// The SQL: newest by rowid, which grows with every insert.
    var sql: StaticString {
        "DELETE FROM access_operation WHERE rowid NOT IN (SELECT rowid FROM access_operation ORDER BY rowid DESC LIMIT ?)"
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Reads of `access_operation`.
enum AccessOperationQuery: StoreQuery {
    /// The row of one command.
    case byID

    /// The command ID.
    typealias Bindings = [UInt8]
    /// The row.
    typealias Row = AccessOperationRow

    /// The SQL.
    var sql: StaticString { "SELECT account_key, tool FROM access_operation WHERE operation_id = ?" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

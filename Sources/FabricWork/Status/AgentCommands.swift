internal import FabricCore
package import FabricJSON
package import FabricStore

/// The payloads of the imported agent-access commands (`agent_command`, agent access 6.3, CR-W12-93): what
/// `OperationStatusReader` reads a command's success from once its intent row is gone.
///
/// Most kinds delete an intent's row when it succeeds (backbone 4.2), and some import their effect with no intent of
/// the command's ID at all (`sync.markRead`, `sync.cancelOutgoing`), so the command ID alone names nothing a kind could
/// read its success from. The importer therefore keeps the payload of every command of `.agentAccess` origin, sealed
/// under the command ID, in the import transaction; the kind's `reading(afterIntentOf:payload:in:)` then reads its own
/// data for that payload (the target's membership, the sent event, the stored marker). The account store holds it, so
/// any process reads it and nothing is lost when `agent.sqlite` is recreated (agent access 11). The newest 4,096 are
/// kept, like the withdrawal markers; an operation older than that reads `unknown`.
package enum AgentCommands {
    /// How many payloads are kept.
    package static let retained = 4_096
    /// The sealed `agent_command.payload` column; the row key is the command ID.
    static let payloadColumn = SealedColumn(module: WorkModule.id, table: "agent_command", column: "payload")

    /// Keeps `payload`, the payload of agent-access command `id` of `kind`, and trims to the newest `retained`.
    static func record(_ id: CommandID, kind: InboxCommandKind, payload: JSONValue, in txn: inout WriteTransaction) throws(StoreFailure) {
        let sealed = try txn.seal(payload.encoded(), column: payloadColumn, rowKey: id.bytes)
        try txn.execute(AgentCommandStatement.insert, Parameters(id.bytes, kind.rawValue, sealed), effect: .bookkeeping)
        try txn.execute(AgentCommandTrim.keepNewest, Int64(retained), effect: .bookkeeping)
    }

    /// The kept payload of command `id`.
    package static func payload(of id: CommandID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> AgentCommandLookup {
        guard let row = try snapshot.query(AgentCommandQuery.byID, id.bytes).first else {
            return .absent
        }
        let plaintext = try snapshot.unseal(row.payload, column: payloadColumn, rowKey: id.bytes)
        guard let document = try? JSONDocument.parse(plaintext) else {
            return .unreadable
        }
        return .found(kind: CommandKindID(row.kind), payload: document)
    }
}

/// An agent-access command's kept payload, or why there is none.
package enum AgentCommandLookup: Sendable {
    /// The command's kind and its payload.
    case found(kind: CommandKindID, payload: JSONDocument)
    /// Not kept: not an agent-access command, not imported yet, or older than the newest 4,096.
    case absent
    /// Kept, but its bytes do not parse.
    case unreadable
}

/// Inserts an `agent_command` row.
private enum AgentCommandStatement: StoreStatement {
    /// Inserts a row stamped with the importing commit.
    case insert

    /// The command ID, the kind and the sealed payload.
    typealias Bindings = Parameters<[UInt8], String, SealedBlob>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR IGNORE INTO agent_command (command_id, kind, payload, imported_commit)
        VALUES (?, ?, ?, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Keeps only the newest `agent_command` rows.
private enum AgentCommandTrim: StoreStatement {
    /// Deletes all but the newest rows.
    case keepNewest

    /// How many are kept.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString {
        """
        DELETE FROM agent_command WHERE command_id NOT IN (
          SELECT command_id FROM agent_command ORDER BY imported_commit DESC, command_id LIMIT ?)
        """
    }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Reads of `agent_command`.
private enum AgentCommandQuery: StoreQuery {
    /// The row of one command.
    case byID

    /// The command ID.
    typealias Bindings = [UInt8]
    /// The kind and the sealed payload.
    typealias Row = AgentCommandRow

    /// The SQL.
    var sql: StaticString { "SELECT kind, payload FROM agent_command WHERE command_id = ?" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// One `agent_command` row.
private struct AgentCommandRow: Sendable, SQLRowDecodable {
    /// The command kind.
    let kind: String
    /// The sealed payload.
    let payload: SealedBlob

    /// Decodes `kind, payload`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        kind = try row.text(0)
        payload = try row.sealed(1)
    }
}

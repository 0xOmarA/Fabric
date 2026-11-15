internal import FabricCore
package import FabricJSON
package import FabricStore

/// The payloads and origins of the imported agent-access commands (`agent_command`, agent access 6.3, CR-W12-93): what
/// `OperationStatusReader` reads a command's success from once its intent row is gone, and whose command it is.
///
/// Most kinds delete an intent's row when it succeeds (backbone 4.2), and some import their effect with no intent of
/// the command's ID at all (`sync.markRead`, `sync.cancelOutgoing`), so the command ID alone names nothing a kind could
/// read its success from. The importer therefore keeps the payload of every command of `.agentAccess` origin, sealed
/// under the command ID, in the import transaction; the kind's `reading(afterIntentOf:payload:in:)` then reads its own
/// data for that payload (the target's membership, the sent event, the stored marker). The account store holds it, so
/// any process reads it and nothing is lost when `agent.sqlite` is recreated (agent access 11). The newest 4,096 are
/// kept, like the withdrawal markers; an operation older than that reads `unknown`.
///
/// The origin is kept beside the payload (CR-W12-109) because the intent that carries it may be gone, or never existed:
/// a command withdrawn before import (kept when the withdrawal drops it), a kind that imports its effect with no
/// intent, and a deleted intent all still answer their own client after an agent restart (4.3's handle table takes
/// the origin from the inbox row, the import record or the intent).
///
/// The engine deletes a row that did not succeed too: a cancel (`IntentControl.cancel`, a send's `sync.cancelOutgoing`),
/// the user's dismissal of a failure, a failure owner's discard and a kind that supersedes failed rows (an own
/// membership change dismissing the room's failed ones) all go through `IntentWrites.delete`. So the row's end is kept
/// beside the payload in the same transaction as the deletion (`recordEnd`): a command whose intent was cancelled reads
/// `cancelled`, a failed one keeps its failure after the dismissal, and only a deleted success reads the kind's success.
package enum AgentCommands {
    /// How many payloads are kept.
    package static let retained = 4_096
    /// The sealed `agent_command.payload` column; the row key is the command ID.
    static let payloadColumn = SealedColumn(module: WorkModule.id, table: "agent_command", column: "payload")
    /// The sealed `agent_command.origin` column; the row key is the command ID.
    static let originColumn = SealedColumn(module: WorkModule.id, table: "agent_command", column: "origin")
    /// The sealed `agent_command.final_state` column; the row key is the command ID.
    static let finalStateColumn = SealedColumn(module: WorkModule.id, table: "agent_command", column: "final_state")

    /// Keeps `payload` and `origin`, those of agent-access command `id` of `kind`, and trims to the newest `retained`.
    /// Besides the importer, a kind that queues a dependent send for an agent's command inside the store records it here
    /// under the send's own ID (a direct chat's first message, `sync.openDM` version 2), so how that send ended is kept
    /// once the engine deletes its row, as for any agent command.
    package static func record(
        _ id: CommandID, kind: InboxCommandKind, payload: JSONValue, origin: CommandOrigin, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let sealed = try txn.seal(payload.encoded(), column: payloadColumn, rowKey: id.bytes)
        let sealedOrigin = try txn.seal(origin.jsonValue().encoded(), column: originColumn, rowKey: id.bytes)
        try txn.execute(AgentCommandStatement.insert, Parameters(id.bytes, kind.rawValue, sealed, sealedOrigin), effect: .bookkeeping)
        try txn.execute(AgentCommandTrim.keepNewest, Int64(retained), effect: .bookkeeping)
    }

    /// Records that the import of command `id` declined what it asked (`ImportEnd.declined`): it ended failed with
    /// `reason`, as a failed intent's kept row does, so its status reads `failed` with its kind's meaning of `reason`.
    static func recordDeclined(_ id: CommandID, reason: TerminalReason, in txn: inout WriteTransaction) throws(StoreFailure) {
        let text = StoredReasonText.text(IntentEnd.failed(reason).jsonValue())
        try txn.execute(AgentCommandEndStatement.record, Parameters(text, id.bytes), effect: .bookkeeping)
    }

    /// Records how the intent of `header` ended, in the transaction that deletes its row, before the row goes; an
    /// intent no kept agent command names (every user and internal intent) changes nothing. A failed row, or one whose
    /// failure its owner took in the failing transaction, keeps its terminal reason, any other row that did not succeed
    /// ends `cancelled`, and a success keeps the intent's last state
    /// (sealed), which is what its kind reads its success from (`sync.setState` the event the server returned).
    static func recordEnd(of header: IntentHeader, _ deletion: IntentDeletion, in txn: inout WriteTransaction) throws(StoreFailure) {
        let command = header.id.bytes
        guard try !txn.query(AgentCommandQuery.byID, command).isEmpty else {
            return
        }
        let end: IntentEnd
        switch (deletion, header.state, header.terminalReason) {
        case (.afterSuccess, _, _): end = .succeeded
        case (.failure(let reason), _, _): end = .failed(reason)
        case (.removal, .failed, .known(let reason)): end = .failed(reason)
        case (.removal, .failed, .absent), (.removal, .failed, .unreadable): end = .failed(.localFault)
        case (.removal, .pending, _), (.removal, .parked, _), (.removal, .awaitingObservation, _), (.removal, .succeeded, _), (.removal, .cancelled, _):
            end = .cancelled
        }
        let text = StoredReasonText.text(end.jsonValue())
        guard case .afterSuccess = deletion, let loaded = try IntentRecords.load(header.id, in: txn) else {
            try txn.execute(AgentCommandEndStatement.record, Parameters(text, command), effect: .bookkeeping)
            return
        }
        let state: JSONValue
        do {
            state = ["kind": .string(header.kind.rawValue), "version": header.payloadVersion.value.jsonValue(), "state": try loaded.state.value()]
        } catch {
            throw .corruptRow(RowLocation(module: WorkModule.id, column: "intent.payload", defect: .undecodableJSON))
        }
        let sealed = try txn.seal(state.encoded(), column: finalStateColumn, rowKey: command)
        try txn.execute(AgentCommandSuccessStatement.record, Parameters(text, sealed, command), effect: .bookkeeping)
    }

    /// The kept payload of command `id`, with how its intent ended once the engine deleted it.
    package static func payload(of id: CommandID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> AgentCommandLookup {
        guard let row = try snapshot.query(AgentCommandQuery.byID, id.bytes).first else {
            return .absent
        }
        let plaintext = try snapshot.unseal(row.payload, column: payloadColumn, rowKey: id.bytes)
        guard let document = try? JSONDocument.parse(plaintext) else {
            return .unreadable
        }
        let originText = try snapshot.unseal(row.origin, column: originColumn, rowKey: id.bytes)
        guard let originDocument = try? JSONDocument.parse(originText), let origin = try? CommandOrigin(json: originDocument.root) else {
            return .unreadable
        }
        let end: KeptEnd
        switch (ReasonColumn<IntentEnd>(row.end), row.finalState) {
        case (.absent, _): end = .noneRecorded
        case (.known(.succeeded), .some(let sealed)):
            let state = try snapshot.unseal(sealed, column: finalStateColumn, rowKey: id.bytes)
            guard let final = try? FinalIntentState(stored: state) else {
                return .unreadable
            }
            end = .succeeded(final)
        case (.known(.succeeded), .none): return .unreadable
        case (.known(.cancelled), _): end = .cancelled
        case (.known(.failed(let reason)), _): end = .failed(reason)
        case (.unreadable, _): return .unreadable
        }
        return .found(KeptAgentCommand(kind: CommandKindID(row.kind), payload: document, origin: origin, end: end))
    }
}

/// Why the engine deletes an intent row.
enum IntentDeletion: Sendable {
    /// It succeeded and its kind keeps no succeeded rows.
    case afterSuccess
    /// It is cancelled, dismissed, discarded or superseded (`IntentWrites.delete`).
    case removal
    /// It failed for good and its kind's failure owner took the failure (`FailureHandling.handledByOwner`), so the row
    /// goes in the failing transaction: it ended failed with this reason, never cancelled.
    case failure(TerminalReason)
}

/// An agent-access command's kept payload, or why there is none.
package enum AgentCommandLookup: Sendable {
    /// The command as kept.
    case found(KeptAgentCommand)
    /// Not kept: not an agent-access command, not imported yet, or older than the newest 4,096.
    case absent
    /// Kept, but its bytes do not parse.
    case unreadable
}

/// One kept agent-access command.
package struct KeptAgentCommand: Sendable {
    /// The command's kind.
    package let kind: CommandKindID
    /// Its payload.
    package let payload: JSONDocument
    /// Its origin, from its envelope at import.
    package let origin: CommandOrigin
    /// How its intent ended, once the engine deleted it.
    package let end: KeptEnd
}

/// Whether a kept command's intent row was deleted, and how it had ended.
package enum KeptEnd: Sendable {
    /// No deletion of an intent of the command's ID was recorded: the intent is still there, or the kind's import was
    /// its effect and made none (`sync.markRead` with nothing to publish, `sync.cancelOutgoing`).
    case noneRecorded
    /// The engine deleted it at success; its last state.
    case succeeded(FinalIntentState)
    /// It was cancelled, then deleted.
    case cancelled
    /// It failed for this reason, then was dismissed or superseded.
    case failed(TerminalReason)
}

/// The last state of an intent the engine deleted at success: its kind, its payload version and the payload, so the
/// command's kind reads its success from what the intent last recorded (agent access 6.3).
package struct FinalIntentState: Sendable {
    /// The intent's kind.
    package let kind: IntentKindID
    /// The payload's version.
    package let version: PayloadVersion
    /// The payload, at `version`.
    package let state: JSONDocument

    /// A live succeeded row's state.
    init(_ loaded: LoadedIntent) throws(JSONDecodingError) {
        kind = loaded.header.kind
        version = loaded.header.payloadVersion
        do {
            state = try JSONDocument.parse(loaded.state.raw.bytes)
        } catch {
            throw StoredReasonText.violation("work.finalState.grammar")
        }
    }

    /// Decodes the stored `{"kind", "version", "state"}`.
    init(stored bytes: [UInt8]) throws(JSONDecodingError) {
        let document: JSONDocument
        do {
            document = try JSONDocument.parse(bytes)
        } catch {
            throw StoredReasonText.violation("work.finalState.grammar")
        }
        kind = IntentKindID(try document.root.decode(String.self, at: "kind"))
        do {
            version = try PayloadVersion(try document.root.decode(Int64.self, at: "version"))
        } catch {
            throw StoredReasonText.violation("work.finalState.version")
        }
        let raw = try document.root.member("state").raw.bytes
        do {
            state = try JSONDocument.parse(raw)
        } catch {
            throw StoredReasonText.violation("work.finalState.grammar")
        }
    }

    /// The payload decoded as `Kind`'s, when the intent was one of `Kind` at a version it reads.
    package func payload<Kind: IntentKind>(as kind: Kind.Type) -> FinalPayload<Kind.Payload> {
        guard self.kind == Kind.id, (try? PayloadVersionRange(Kind.payloadVersions))?.reads(version) == true,
            let payload = try? Kind.decodePayload(state.root, version: version)
        else {
            return .unreadable
        }
        return .found(payload)
    }
}

/// A deleted success's payload as its kind reads it.
package enum FinalPayload<Payload: Sendable>: Sendable {
    /// The payload.
    case found(Payload)
    /// Another kind's, or a version this build does not read.
    case unreadable
}

/// How a deleted intent had ended (agent access 6.3), stored in `agent_command.ending` as `["succeeded"]`,
/// `["cancelled"]` or `["failed", terminal reason]`.
package enum IntentEnd: Sendable, Equatable, JSONCodable {
    /// It succeeded and the engine deleted it (backbone 4.2).
    case succeeded
    /// It was cancelled before it ended (by the user, a `sync.cancelOutgoing`, a failure owner's discard).
    case cancelled
    /// It failed for this reason and was then dismissed or superseded.
    case failed(TerminalReason)

    /// The JSON array form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .succeeded: ["succeeded"]
        case .cancelled: ["cancelled"]
        case .failed(let reason): ["failed", reason.jsonValue()]
        }
    }

    /// Decodes the JSON array form.
    package init(json: JSONView) throws(JSONDecodingError) {
        let parts = try json.elements()
        guard let head = parts.first else {
            throw StoredReasonText.violation("work.intentEnd.empty")
        }
        switch (try head.string(), parts.count) {
        case ("succeeded", 1): self = .succeeded
        case ("cancelled", 1): self = .cancelled
        case ("failed", 2): self = .failed(try TerminalReason(json: parts[1]))
        default: throw StoredReasonText.violation("work.intentEnd.unknown")
        }
    }
}

/// Records how a kept command's intent ended.
private enum AgentCommandEndStatement: StoreStatement {
    /// Sets `ending` of one command; no row when the intent is not an agent command's.
    case record

    /// The stored end and the command ID.
    typealias Bindings = Parameters<String, [UInt8]>

    /// The SQL.
    var sql: StaticString { "UPDATE agent_command SET ending = ? WHERE command_id = ?" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Records a kept command's success with its intent's last state.
private enum AgentCommandSuccessStatement: StoreStatement {
    /// Sets `ending` and `final_state` of one command.
    case record

    /// The stored end, the sealed state and the command ID.
    typealias Bindings = Parameters<String, SealedBlob, [UInt8]>

    /// The SQL.
    var sql: StaticString { "UPDATE agent_command SET ending = ?, final_state = ? WHERE command_id = ?" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Inserts an `agent_command` row.
private enum AgentCommandStatement: StoreStatement {
    /// Inserts a row stamped with the importing commit.
    case insert

    /// The command ID, the kind, the sealed payload and the sealed origin.
    typealias Bindings = Parameters<[UInt8], String, SealedBlob, SealedBlob>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR IGNORE INTO agent_command (command_id, kind, payload, origin, imported_commit)
        VALUES (?, ?, ?, ?, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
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
    var sql: StaticString { "SELECT kind, payload, origin, ending, final_state FROM agent_command WHERE command_id = ?" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// One `agent_command` row.
private struct AgentCommandRow: Sendable, SQLRowDecodable {
    /// The command kind.
    let kind: String
    /// The sealed payload.
    let payload: SealedBlob
    /// The sealed origin.
    let origin: SealedBlob
    /// The stored end, NULL while the intent was not deleted.
    let end: String?
    /// A deleted success's sealed last state.
    let finalState: SealedBlob?

    /// Decodes `kind, payload, origin, ending, final_state`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        kind = try row.text(0)
        payload = try row.sealed(1)
        origin = try row.sealed(2)
        end = try row.optionalText(3)
        finalState = try row.optionalBlob(4).map(SealedBlob.init(bytes:))
    }
}

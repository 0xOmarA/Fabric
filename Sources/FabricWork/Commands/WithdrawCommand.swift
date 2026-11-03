internal import FabricCore
package import FabricJSON
package import FabricStore

/// Withdraws a command still in the inbox (agent access 7.3, 4.6, CR-W12-50): `work.withdrawCommand(target)`. The
/// importer reads every withdrawal in the inbox before it imports anything, writes the target's import tombstone and a
/// withdrawal marker in its first transaction, and so drops the target unimported, whatever page either row is on;
/// a target already imported is left to its kind's `CancelRule`. The withdrawal itself creates no intent.
///
/// Only agent access's cancel route builds one (its class is `.cancellation`), for an operation whose origin names the
/// calling client, or the revoked client on revocation.
///
/// ```swift
/// let command = try Command(WithdrawCommand(target: operation), lane: .independent, origin: origin)
/// ```
package struct WithdrawCommand: CommandPayload {
    /// `work.withdrawCommand`.
    package static let kind = CommandKindID("work.withdrawCommand")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The command to withdraw.
    package let target: CommandID

    /// A withdrawal of `target`.
    package init(target: CommandID) {
        self.target = target
    }

    /// Decodes `{"target": "<32 hex>"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        do {
            target = try CommandID(bytes: try HexBytes.bytes(of: try json.decode(String.self, at: "target"), count: 16))
        } catch let error as JSONDecodingError {
            throw error
        } catch {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "work.withdrawCommand.target")))
        }
    }

    /// Encodes `{"target": "<32 hex>"}`.
    package func jsonValue() -> JSONValue {
        ["target": .string(HexBytes.text(of: target.bytes))]
    }
}

/// The withdrawal markers of `withdrawn_command` (agent access 7.3): which commands a withdrawal dropped unimported, so
/// `OperationStatusReader` answers `cancelled` for them. The newest 4,096 are kept.
package enum WithdrawnCommands {
    /// How many markers are kept.
    package static let retained = 4_096

    /// Whether `id` was withdrawn before import.
    package static func isWithdrawn(_ id: CommandID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        try !snapshot.query(WithdrawnQuery.byID, id.bytes).isEmpty
    }

    /// Marks `id` withdrawn and keeps the newest markers.
    static func mark(_ id: CommandID, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(WithdrawnStatement.insert, id.bytes, effect: .bookkeeping)
        try txn.execute(WithdrawnTrim.keepNewest, Int64(retained), effect: .bookkeeping)
    }
}

/// Inserts a `withdrawn_command` marker.
enum WithdrawnStatement: StoreStatement {
    /// Inserts a marker stamped with the writing commit (a repeated withdrawal keeps the first).
    case insert

    /// The command ID.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR IGNORE INTO withdrawn_command (command_id, withdrawn_commit)
        VALUES (?, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Keeps only the newest `withdrawn_command` markers.
enum WithdrawnTrim: StoreStatement {
    /// Deletes all but the newest markers.
    case keepNewest

    /// How many are kept.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString {
        """
        DELETE FROM withdrawn_command WHERE command_id NOT IN (
          SELECT command_id FROM withdrawn_command ORDER BY withdrawn_commit DESC, command_id LIMIT ?)
        """
    }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Reads of `withdrawn_command`.
enum WithdrawnQuery: StoreQuery {
    /// The marker of one command.
    case byID

    /// The command ID.
    typealias Bindings = [UInt8]
    /// One column.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT withdrawn_commit FROM withdrawn_command WHERE command_id = ?" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// The withdrawal's registration (agent access 6.3): a `.cancellation` value only the gateway's cancel route builds. It
/// never becomes an intent: the importer applies it and keeps an agent's payload (`AgentCommands`), so it reads
/// `succeeded` with its target once imported. What became of the target is the target's own status, `cancelled` when
/// the withdrawal dropped it unimported.
extension WithdrawCommand: RegisteredCommandPayload {
    /// What a withdrawal leaves: the target.
    package struct Success: KindSuccess {
        /// The withdrawn command.
        package let target: CommandID

        /// The success of a withdrawal of `target`.
        package init(target: CommandID) {
            self.target = target
        }

        /// Decodes `{"target"}`.
        package init(json: JSONView) throws(JSONDecodingError) {
            target = try WithdrawCommand(json: json).target
        }

        /// Encodes `{"target"}`.
        package func jsonValue() -> JSONValue {
            WithdrawCommand(target: target).jsonValue()
        }
    }

    /// Only the cancel route builds it.
    package var actionClass: PayloadActionClass {
        .cancellation
    }

    /// The user is shown that a request is withdrawn.
    package var preview: CommandPreview {
        CommandPreview(rows: [PreviewRow(label: "Change", value: .fabric("Withdraw a request"))], stepLine: .none)
    }

    /// Any context may carry it (the gateway's cancel route).
    package static let submission = SubmissionRule.anyContext
    /// The agent submits it.
    package static let consent = ConsentRule.agentSubmits
    /// It cannot fail on its own.
    package static let failureReasons: [KindFailureReason] = []
    /// It never waits.
    package static let waits: [RegisteredWait] = []
    /// It is never cancelled.
    package static let cancelRule = CancelRule.beforeImportOnly

    /// It never becomes an intent.
    package static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<Success> {
        .followIntent
    }

    /// It never becomes an intent.
    package static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        .unavailable
    }

    /// Applied at import, which kept its payload: it succeeded, naming its target.
    package static func reading(afterIntentOf command: CommandID, payload: WithdrawCommand, after: AfterIntent, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> FinishedReading<Success>
    {
        .succeeded(Success(target: payload.target))
    }

    /// It never becomes an intent, so it never fails.
    package static func failure(of reason: TerminalReason, payload: WithdrawCommand, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> FailureMeaning {
        .shared
    }
}

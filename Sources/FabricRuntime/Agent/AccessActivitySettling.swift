package import FabricCore
package import FabricStore

/// The activity rows whose operation had not ended when its call answered (agent access 11): a call answered `queued`,
/// `running` or `waiting` is listed `in_progress` ("In progress"), one that asked the user first `asked` ("Waiting for your
/// approval"), so the log never says Done before the operation is done. The agent's `ActivitySettler` later sets the
/// row's outcome to how the operation ended and, when the user answered an ask, appends that answer as its own row, in
/// one transaction, once: the update applies only while the row still holds the outcome it was read with.
///
/// ```swift
/// for open in try await store.openActivity() { … }
/// _ = try await store.settleActivity(open.seq, from: .asked, to: .refused(code: "refused_by_user"), answer: answer)
/// ```
extension AgentStatusStore {
    /// Every row still waiting for its operation, oldest first: read once per agent start (a scan of the log, at most
    /// `maximumActivityPerAccount` rows per account) and then followed in memory.
    package func openActivity() async throws(StoreFailure) -> [OpenActivity] {
        try await database.read { txn throws(StoreFailure) in
            try txn.query(AccessActivityOpenQuery.all, NoBindings())
        }
    }

    /// Sets row `seq`'s outcome to `to` when it still is `from`, and in the same transaction appends `answer` (a listed
    /// row with its sealed detail) when given; answers whether the row changed. A row that changed before, or that a
    /// clear deleted, changes nothing and appends nothing.
    package func settleActivity(
        _ seq: Int64, from: ActivityOutcome, to: ActivityOutcome, answer: ActivityRecord?,
        detail: (@Sendable (Int64) throws(StoreFailure) -> SealedBlob)? = nil
    ) async throws(StoreFailure) -> Bool {
        let fresh = RuntimeRandom.sixteenBytes()
        let lineage = lineage
        return try await database.write { txn throws(StoreFailure) in
            try txn.execute(AccessActivitySettle.outcome, Parameters(to.text, seq, from.text))
            guard try txn.changes() == 1 else {
                return false
            }
            if let answer {
                try Self.ensureIdentity(&txn, fresh: fresh, lineage: lineage)
                try txn.execute(AccessActivityInsert.row, ActivityBinding(answer, aggregate: nil).parameters)
                let inserted = try txn.query(LastInsertQuery.rowid, NoBindings()).first ?? 0
                if let detail {
                    try txn.execute(AccessActivityDetail.set, Parameters(try detail(inserted).bytes, inserted))
                }
            }
            return true
        }
    }
}

/// One row whose operation had not ended (agent access 11).
package struct OpenActivity: Sendable, Equatable, SQLRowDecodable {
    /// The row's seq.
    package let seq: Int64
    /// The client.
    package let client: ClientKey?
    /// The account.
    package let account: AccountKey?
    /// The tool.
    package let tool: String?
    /// `inProgress` or `asked`.
    package let outcome: ActivityOutcome?
    /// The operation the call started.
    package let operation: CommandID?
    /// The sealed detail (the conversation), copied into an answer's row.
    package let detail: SealedBlob?

    /// A row from its parts, for tests.
    package init(
        seq: Int64, client: ClientKey?, account: AccountKey?, tool: String?, outcome: ActivityOutcome?, operation: CommandID?, detail: SealedBlob?
    ) {
        self.seq = seq
        self.client = client
        self.account = account
        self.tool = tool
        self.outcome = outcome
        self.operation = operation
        self.detail = detail
    }

    /// Decodes `seq, client_key, account_key, tool, outcome, operation, detail`.
    package init(row cursor: borrowing RowCursor) throws(StoreFailure) {
        seq = try cursor.int64(0)
        client = try cursor.optionalBlob(1).flatMap { try? ClientKey(bytes: $0) }
        account = try cursor.optionalBlob(2).flatMap { try? AccountKey(String(decoding: $0, as: UTF8.self)) }
        tool = try cursor.optionalText(3)
        outcome = ActivityOutcome(text: try cursor.text(4))
        operation = try cursor.optionalBlob(5).flatMap { try? CommandID(bytes: $0) }
        detail = try cursor.optionalBlob(6).map(SealedBlob.init(bytes:))
    }
}

/// The rows still waiting for their operation.
enum AccessActivityOpenQuery: StoreQuery {
    /// Every one, oldest first.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// A row.
    typealias Row = OpenActivity

    /// The SQL.
    var sql: StaticString {
        """
        SELECT seq, client_key, account_key, tool, outcome, operation, detail FROM access_activity
        WHERE operation IS NOT NULL AND outcome IN ('in_progress', 'asked') ORDER BY seq
        """
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Settles one row's outcome.
enum AccessActivitySettle: StoreStatement {
    /// From the outcome it was read with to the new one.
    case outcome

    /// The new outcome, the seq, the outcome it must still hold.
    typealias Bindings = Parameters<String, Int64, String>

    /// The SQL.
    var sql: StaticString { "UPDATE access_activity SET outcome = ? WHERE seq = ? AND outcome = ?" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

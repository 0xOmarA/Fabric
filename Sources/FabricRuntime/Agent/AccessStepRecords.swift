package import FabricCore
package import FabricStore
package import FabricWork

/// The `access_step` rows of `agent.sqlite` (agent access 4.3, 4.7, CR-W12-107): one row per Fabric-side step, written
/// only by the agent, read by the app's step sheet.
///
/// A row names who made the step and for which tool and arguments, so a repeated call with the same arguments joins
/// the pending step instead of making a second one; the `CommandID` derived from the step id, so `get_operation` finds a
/// step before its command exists; its state, moved only by compare-and-set so an Allow, a withdrawal and a submission
/// that race leave one of them in effect; the sealed body; and its expiry on the homeserver's clock (no local instant
/// is persisted, BB Law 14). Closed rows beyond the newest 1,024 are trimmed in the transaction that inserts a step.
///
/// ```swift
/// let row = try await store.insertAccessStep(step)       // the row now stored for its id
/// let moved = try await store.moveAccessStep(step.id, from: [.allowed], to: .done)
/// ```
extension AgentStatusStore {
    /// How many closed rows are kept.
    package static let retainedClosedAccessSteps = 1_024

    /// Inserts `step` unless a row of its id exists, keeps the newest closed rows, and answers the row now stored for
    /// the id: `step`, or the row that was there.
    package func insertAccessStep(_ step: AccessStepRow) async throws(StoreFailure) -> AccessStepRow {
        try await insertAccessStep(step, display: nil)
    }

    /// Inserts `step` as `insertAccessStep(_:)` does and, when the row is new, its sealed `display` for the app's ask
    /// card in the same transaction; closed steps' displays go with their rows.
    package func insertAccessStep(_ step: AccessStepRow, display: SealedBlob?) async throws(StoreFailure) -> AccessStepRow {
        let bindings = Parameters(
            step.id.bytes, step.client.bytes, Array(step.account.rawValue.utf8), step.kind.rawValue, step.tool.rawValue, step.arguments.bytes,
            step.command.bytes, step.state.rawValue, step.body.bytes, step.expiresAt.milliseconds)
        let stored = try await database.write { txn throws(StoreFailure) in
            try txn.execute(AccessStepInsert.row, bindings)
            if let display, try txn.changes() == 1 {
                try txn.execute(AccessStepDisplayInsert.row, Parameters(step.id.bytes, display.bytes))
            }
            try txn.execute(AccessStepTrim.keepNewestClosed, Int64(Self.retainedClosedAccessSteps))
            try txn.execute(AccessStepDisplayTrim.orphans, NoBindings())
            return try txn.query(AccessStepQuery.byID, step.id.bytes).first
        }
        guard let stored, let row = stored.row else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "an inserted access_step row did not read back"))
        }
        return row
    }

    /// Swaps the sealed bodies of steps `first` and `second`, keeping everything else of each row, in one transaction:
    /// a change to the file as another process would make it (agent access 17.3's `swapStepBodies`, AA-S4), after which
    /// each body fails its own row's associated data. False when either row is missing.
    package func swapAccessStepBodies(_ first: StepID, _ second: StepID) async throws(StoreFailure) -> Bool {
        try await database.write { txn throws(StoreFailure) -> Bool in
            guard let one = try txn.query(AccessStepQuery.byID, first.bytes).first?.row, let other = try txn.query(AccessStepQuery.byID, second.bytes).first?.row
            else {
                return false
            }
            try txn.execute(AccessStepBodyUpdate.body, Parameters(other.body.bytes, first.bytes))
            try txn.execute(AccessStepBodyUpdate.body, Parameters(one.body.bytes, second.bytes))
            return true
        }
    }

    /// The row of step `id`, absent when none was written, it was trimmed, or this build cannot read it.
    package func accessStep(_ id: StepID) async throws(StoreFailure) -> AccessStepRow? {
        try await database.read { txn throws(StoreFailure) in
            try txn.query(AccessStepQuery.byID, id.bytes).first
        }?.row
    }

    /// The row whose step-derived command is `command`.
    package func accessStep(command: CommandID) async throws(StoreFailure) -> AccessStepRow? {
        try await database.read { txn throws(StoreFailure) in
            try txn.query(AccessStepQuery.byCommand, command.bytes).first
        }?.row
    }

    /// The open (pending or allowed) step of `client` on `account` for `tool` with `arguments`, if one exists.
    package func openAccessStep(
        client: ClientKey, account: AccountKey, tool: CommandTag, arguments: ArgumentDigest
    ) async throws(StoreFailure) -> AccessStepRow? {
        let bindings = Parameters(client.bytes, Array(account.rawValue.utf8), tool.rawValue, arguments.bytes)
        return try await database.read { txn throws(StoreFailure) in
            try txn.query(AccessStepOpenQuery.matching, bindings).first
        }?.row
    }

    /// Every open step, oldest first: what a change of agent access walks to withdraw (4.6) and what the agent's step
    /// runner reads answers for.
    package func openAccessSteps() async throws(StoreFailure) -> [AccessStepRow] {
        try await database.read { txn throws(StoreFailure) in
            try txn.query(AccessStepOpenRows.all, NoBindings())
        }.compactMap(\.row)
    }

    /// Moves step `id` to `state` when its row is in one of `from`; answers whether it moved.
    package func moveAccessStep(_ id: StepID, from: Set<StepState>, to state: StepState) async throws(StoreFailure) -> Bool {
        let codes = from.map(\.rawValue)
        guard !codes.isEmpty else {
            return false
        }
        let mask = codes.reduce(Int64(0)) { $0 | (1 << $1) }
        return try await database.write { txn throws(StoreFailure) in
            try txn.execute(AccessStepMove.state, Parameters(state.rawValue, id.bytes, mask))
            return try txn.changes() == 1
        }
    }
}

/// One `access_step` row (agent access 4.3).
package struct AccessStepRow: Sendable, Hashable {
    /// The step.
    package let id: StepID
    /// The client that made it.
    package let client: ClientKey
    /// The account it acts on.
    package let account: AccountKey
    /// The step's kind.
    package let kind: StepKindName
    /// The tool whose call made it.
    package let tool: CommandTag
    /// The digest of that call's decoded input.
    package let arguments: ArgumentDigest
    /// The command identity derived from the step id.
    package let command: CommandID
    /// Where the step is.
    package let state: StepState
    /// The sealed body, opened only under the account's step key with the row's associated data.
    package let body: SealedStepBody
    /// When the step expires, on the account's homeserver clock.
    package let expiresAt: ServerInstant

    /// A row from its parts.
    package init(
        id: StepID, client: ClientKey, account: AccountKey, kind: StepKindName, tool: CommandTag, arguments: ArgumentDigest, command: CommandID,
        state: StepState, body: SealedStepBody, expiresAt: ServerInstant
    ) {
        self.id = id
        self.client = client
        self.account = account
        self.kind = kind
        self.tool = tool
        self.arguments = arguments
        self.command = command
        self.state = state
        self.body = body
        self.expiresAt = expiresAt
    }

    /// The associated data the body is sealed with (agent access 4.3): `agent|access_step|body|` and the step id, the
    /// client key, the account key and the step kind, so a body swapped in from another row never opens.
    package var bodyBinding: [UInt8] {
        Array("agent|access_step|body|\(id.hex)\(client.hex)\(account.rawValue)\(kind.rawValue)".utf8)
    }
}

/// A step body as sealed: opaque bytes the agent writes and the app's step sheet opens (agent access 4.3, 4.7).
package struct SealedStepBody: Sendable, Hashable {
    /// The sealed bytes.
    package let bytes: [UInt8]

    /// Wraps sealed bytes.
    package init(bytes: [UInt8]) {
        self.bytes = bytes
    }
}

/// One `access_step` row as stored, decoded leniently: a row this build cannot read is skipped, never a failure.
struct AccessStepStoredRow: Sendable, SQLRowDecodable {
    /// The row, when every column decodes.
    let row: AccessStepRow?

    /// Decodes `step_id, client_key, account_key, kind, tool, arguments, command_id, state, body, expires_at`.
    init(row cursor: borrowing RowCursor) throws(StoreFailure) {
        let id = try cursor.blob(0)
        let client = try cursor.blob(1)
        let account = try cursor.blob(2)
        let kind = try cursor.text(3)
        let tool = try cursor.text(4)
        let arguments = try cursor.blob(5)
        let command = try cursor.blob(6)
        let state = try cursor.int64(7)
        let body = try cursor.blob(8)
        let expires = try cursor.int64(9)
        guard let stepID = try? StepID(bytes: id), let clientKey = try? ClientKey(bytes: client),
            let accountKey = try? AccountKey(String(decoding: account, as: UTF8.self)), let kindName = try? StepKindName(kind),
            let toolTag = try? CommandTag(tool), let digest = try? ArgumentDigest(bytes: arguments), let commandID = try? CommandID(bytes: command),
            let stepState = StepState(rawValue: state)
        else {
            row = nil
            return
        }
        row = AccessStepRow(
            id: stepID, client: clientKey, account: accountKey, kind: kindName, tool: toolTag, arguments: digest, command: commandID,
            state: stepState, body: SealedStepBody(bytes: body), expiresAt: ServerInstant(milliseconds: expires))
    }
}

/// Inserts one `access_step` row; a repeated step id keeps its first row.
enum AccessStepInsert: StoreStatement {
    /// The insert.
    case row

    /// Step, client, account, kind, tool, arguments, command, state, body, expiry.
    typealias Bindings = Parameters<[UInt8], [UInt8], [UInt8], String, String, [UInt8], [UInt8], Int64, [UInt8], Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO access_step (step_id, client_key, account_key, kind, tool, arguments, command_id, state, body, expires_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT (step_id) DO NOTHING
        """
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Moves one `access_step` row's state when its current state's bit is in the mask (compare-and-set).
enum AccessStepMove: StoreStatement {
    /// The move.
    case state

    /// The new state, the step id and the mask of states it may move from.
    typealias Bindings = Parameters<Int64, [UInt8], Int64>

    /// The SQL.
    var sql: StaticString {
        "UPDATE access_step SET state = ? WHERE step_id = ? AND ((? >> state) & 1) = 1"
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Keeps only the newest closed `access_step` rows.
enum AccessStepTrim: StoreStatement {
    /// Deletes all but the newest closed rows; open rows are never trimmed.
    case keepNewestClosed

    /// How many closed rows are kept.
    typealias Bindings = Int64

    /// The SQL: newest by rowid, which grows with every insert.
    var sql: StaticString {
        """
        DELETE FROM access_step WHERE state NOT IN (1, 2) AND rowid NOT IN
        (SELECT rowid FROM access_step WHERE state NOT IN (1, 2) ORDER BY rowid DESC LIMIT ?)
        """
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// The rewrite of one row's sealed body, which only `swapAccessStepBodies` runs (AA-S4's file-level change).
enum AccessStepBodyUpdate: StoreStatement {
    /// Sets the body of the row of one step id.
    case body

    /// The new body and the step id.
    typealias Bindings = Parameters<[UInt8], [UInt8]>

    /// The SQL.
    var sql: StaticString { "UPDATE access_step SET body = ? WHERE step_id = ?" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Reads of one `access_step` row by a 16-byte key.
enum AccessStepQuery: StoreQuery {
    /// The row of one step id.
    case byID
    /// The row of one step-derived command.
    case byCommand

    /// The key.
    typealias Bindings = [UInt8]
    /// The row.
    typealias Row = AccessStepStoredRow

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .byID:
            "SELECT step_id, client_key, account_key, kind, tool, arguments, command_id, state, body, expires_at FROM access_step WHERE step_id = ?"
        case .byCommand:
            "SELECT step_id, client_key, account_key, kind, tool, arguments, command_id, state, body, expires_at FROM access_step WHERE command_id = ?"
        }
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// The open `access_step` row of one client, account, tool and argument digest.
enum AccessStepOpenQuery: StoreQuery {
    /// The query.
    case matching

    /// Client, account, tool, arguments.
    typealias Bindings = Parameters<[UInt8], [UInt8], String, [UInt8]>
    /// The row.
    typealias Row = AccessStepStoredRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT step_id, client_key, account_key, kind, tool, arguments, command_id, state, body, expires_at FROM access_step
        WHERE client_key = ? AND account_key = ? AND tool = ? AND arguments = ? AND state IN (1, 2) ORDER BY rowid LIMIT 1
        """
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Every open `access_step` row, oldest first.
enum AccessStepOpenRows: StoreQuery {
    /// The query.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = AccessStepStoredRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT step_id, client_key, account_key, kind, tool, arguments, command_id, state, body, expires_at FROM access_step
        WHERE state IN (1, 2) ORDER BY rowid
        """
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// The step displays the app's ask card reads (agent access 4.7).
extension AgentStatusStore {
    /// Every open step (pending or allowed) with its sealed display, oldest first; a step an older agent stored has none.
    package func openStepDisplays() async throws(StoreFailure) -> [OpenStepDisplay] {
        try await database.read { txn throws(StoreFailure) in
            try txn.query(AccessStepDisplayQuery.open, NoBindings())
        }
    }
}

/// One open step as the ask card reads it.
package struct OpenStepDisplay: Sendable, Equatable, SQLRowDecodable {
    /// The step's id bytes.
    package let step: [UInt8]
    /// The account it acts on.
    package let account: AccountKey?
    /// When it lapses, on the account's homeserver clock.
    package let expiresAt: ServerInstant
    /// Its sealed display; absent for a step an older agent stored.
    package let display: SealedBlob?
    /// What an answer to this row covers (`StepAnswerTerms`): the card keeps it beside the ask it drew, so the answer
    /// covers this row and no later one stored under the same id; absent when a column does not decode.
    package let terms: StepAnswerTerms?

    /// A row from its parts, for tests.
    package init(step: [UInt8], account: AccountKey?, expiresAt: ServerInstant, display: SealedBlob?, terms: StepAnswerTerms? = nil) {
        self.step = step
        self.account = account
        self.expiresAt = expiresAt
        self.display = display
        self.terms = terms
    }

    /// Decodes `step_id, account_key, expires_at, display, client_key, tool, arguments`.
    package init(row cursor: borrowing RowCursor) throws(StoreFailure) {
        step = try cursor.blob(0)
        account = try? AccountKey(String(decoding: try cursor.blob(1), as: UTF8.self))
        expiresAt = ServerInstant(milliseconds: try cursor.int64(2))
        display = try cursor.optionalBlob(3).map(SealedBlob.init(bytes:))
        let client = try cursor.blob(4)
        let tool = try cursor.text(5)
        let arguments = try cursor.blob(6)
        if let id = try? StepID(bytes: step), let account, let clientKey = try? ClientKey(bytes: client), let toolTag = try? CommandTag(tool),
            let digest = try? ArgumentDigest(bytes: arguments)
        {
            terms = StepAnswerTerms(step: id, client: clientKey, account: account, tool: toolTag, arguments: digest, expiresAt: expiresAt)
        } else {
            terms = nil
        }
    }
}

/// Writes one step display.
enum AccessStepDisplayInsert: StoreStatement {
    /// The display of a new step.
    case row

    /// The step id and the sealed display.
    typealias Bindings = Parameters<[UInt8], [UInt8]>

    /// The SQL.
    var sql: StaticString { "INSERT INTO access_step_display (step_id, display) VALUES (?, ?) ON CONFLICT (step_id) DO NOTHING" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Deletes the displays whose step row is gone.
enum AccessStepDisplayTrim: StoreStatement {
    /// Every orphan.
    case orphans

    /// None.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM access_step_display WHERE step_id NOT IN (SELECT step_id FROM access_step)" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// The open steps with their displays.
enum AccessStepDisplayQuery: StoreQuery {
    /// Pending or allowed, oldest first.
    case open

    /// None.
    typealias Bindings = NoBindings
    /// A row.
    typealias Row = OpenStepDisplay

    /// The SQL.
    var sql: StaticString {
        """
        SELECT s.step_id, s.account_key, s.expires_at, d.display, s.client_key, s.tool, s.arguments FROM access_step s
        LEFT JOIN access_step_display d ON d.step_id = s.step_id
        WHERE s.state IN (1, 2) ORDER BY s.rowid
        """
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

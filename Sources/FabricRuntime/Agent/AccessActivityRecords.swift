package import FabricCore
package import FabricStore
internal import FabricWork

/// The `access_activity` rows of `agent.sqlite` (agent access 11): the activity log the user sees, written only by the
/// agent. A call that changed or tried to change something, a refusal of a client with a grant and an approval event
/// each get a listed row; reads and pushes are counted, one row per (client, account, tool, conversation, hour) whose
/// count each call's own write raises, never held in memory, so a killed agent loses no read or push count. The
/// refusals of clients with no grant (unapproved and denied) are held in memory and written as account-less counted
/// rows, per client, tool and outcome with no hour (an account-less row has no homeserver clock), at the client's first
/// refusal and then at most once per 10 minutes (`countActivity(_: [AccountlessCount])`), so those not yet written are
/// lost when the agent stops.
///
/// Times are the account's homeserver clock (Law 14: no local instant is persisted); an account-less row has none.
/// Bounds, pruned in the writing transaction: per account the newest 10,000 rows within 90 days of the newest (checked
/// at every 256th insert of that account, counted in `access_activity_inserts`, so other accounts' inserts never
/// postpone it), and the newest 2,000 account-less rows (checked at each of their inserts), so copying a binary to make
/// new clients cannot grow the file without bound. The rows of an account that left the registry go at the next agent
/// start (`startActivityLog`). No timer.
///
/// ```swift
/// let seq = try await store.appendActivity(record, detail: { seq throws(StoreFailure) in try keys.seal(targets, column: .activityDetail, rowKey: seq) })
/// ```
extension AgentStatusStore {
    /// The most rows per account (11).
    package static let maximumActivityPerAccount = 10_000
    /// The most account-less rows (11, 12.2).
    package static let maximumAccountlessActivity = 2_000
    /// How long an account's rows are kept, on its homeserver clock (11).
    package static let activityRetention: Int64 = 90 * 86_400_000
    /// Every this many inserts an account's bounds are checked (11).
    package static let activityPruneInterval: Int64 = 256

    /// Appends a listed row and seals its detail for its own `seq`; answers the seq.
    package func appendActivity(
        _ record: ActivityRecord, detail: (@Sendable (Int64) throws(StoreFailure) -> SealedBlob)? = nil
    ) async throws(StoreFailure) -> Int64 {
        let bindings = ActivityBinding(record, aggregate: nil)
        let fresh = RuntimeRandom.sixteenBytes()
        let lineage = lineage
        return try await database.write { txn throws(StoreFailure) in
            try Self.ensureIdentity(&txn, fresh: fresh, lineage: lineage)
            try txn.execute(AccessActivityInsert.row, bindings.parameters)
            let seq = try txn.query(LastInsertQuery.rowid, NoBindings()).first ?? 0
            if let detail {
                try txn.execute(AccessActivityDetail.set, Parameters(try detail(seq).bytes, seq))
            }
            try Self.prune(&txn, after: record)
            return seq
        }
    }

    /// Counts one more read or push in `record`'s row for `aggregate`, creating it with count 1 (and its sealed detail)
    /// on the first; one indexed write. The refusals of clients with no grant go through
    /// `countActivity(_: [AccountlessCount])` instead.
    package func countActivity(
        _ record: ActivityRecord, aggregate: ActivityAggregate, detail: (@Sendable (Int64) throws(StoreFailure) -> SealedBlob)? = nil
    ) async throws(StoreFailure) {
        let bindings = ActivityBinding(record, aggregate: aggregate.text)
        let fresh = RuntimeRandom.sixteenBytes()
        let lineage = lineage
        try await database.write { txn throws(StoreFailure) in
            try Self.ensureIdentity(&txn, fresh: fresh, lineage: lineage)
            try txn.execute(AccessActivityInsert.counted, bindings.parameters)
            guard try txn.changes() == 1, try txn.query(AccessActivityAggregateCount.of, aggregate.text).first == 1 else {
                return
            }
            let seq = try txn.query(LastInsertQuery.rowid, NoBindings()).first ?? 0
            if let detail {
                try txn.execute(AccessActivityDetail.set, Parameters(try detail(seq).bytes, seq))
            }
            try Self.prune(&txn, after: record)
        }
    }

    /// Adds each of `counts` to its account-less row, creating the row with that count on the first, in one write: the
    /// refusals of clients with no grant that the agent counted in memory since its last write for the client (agent
    /// access 4.4 step 2, 11).
    package func countActivity(_ counts: [AccountlessCount]) async throws(StoreFailure) {
        let fresh = RuntimeRandom.sixteenBytes()
        let lineage = lineage
        try await database.write { txn throws(StoreFailure) in
            try Self.ensureIdentity(&txn, fresh: fresh, lineage: lineage)
            for item in counts {
                let aggregate = ActivityAggregate(item.record, conversation: nil)
                let bindings = ActivityBinding(item.record, aggregate: aggregate.text)
                try txn.execute(AccessActivityAdd.counts, AccessActivityAdd.bindings(bindings, count: item.count))
                guard try txn.query(AccessActivityAggregateCount.of, aggregate.text).first == item.count else {
                    continue
                }
                try Self.prune(&txn, after: item.record)
            }
        }
    }

    /// The rows after `seq`, oldest first, at most `limit` (the app's pane reads them).
    package func activity(after seq: Int64, limit: Int) async throws(StoreFailure) -> [StoredActivity] {
        try await database.read { txn throws(StoreFailure) in
            try txn.query(AccessActivityQuery.after, Parameters(seq, Int64(limit)))
        }
    }

    /// The rows before `seq`, newest first, at most `limit`, of `client` only when one is named: one page of the activity
    /// sheet in Settings › Agents (11), which reads older pages by passing the oldest seq it shows.
    package func activity(before seq: Int64, client: ClientKey?, limit: Int) async throws(StoreFailure) -> [StoredActivity] {
        try await database.read { txn throws(StoreFailure) in
            switch client {
            case .some(let client): try txn.query(AccessActivityNewest.ofClient, .ofClient(seq, client.bytes, Int64(limit)))
            case .none: try txn.query(AccessActivityNewest.all, .all(seq, Int64(limit)))
            }
        }
    }

    /// When each client that has a timed row last acted, on its account's homeserver clock: the "Last used" of Settings
    /// › Agents (16). A client whose rows carry no time (refusals before approval) is absent.
    package func lastActivity() async throws(StoreFailure) -> [ClientKey: ServerInstant] {
        let rows = try await database.read { txn throws(StoreFailure) in
            try txn.query(AccessActivityLastUsed.perClient, NoBindings())
        }
        var last: [ClientKey: ServerInstant] = [:]
        for row in rows {
            if let client = try? ClientKey(bytes: row.client) {
                last[client] = ServerInstant(milliseconds: row.at)
            }
        }
        return last
    }

    /// The number of rows of `account` (`nil` for the account-less rows), for the bounds' tests.
    package func activityCount(of account: AccountKey?) async throws(StoreFailure) -> Int {
        let count = try await database.read { txn throws(StoreFailure) in
            switch account {
            case .some(let account): try txn.query(AccessActivityCount.account, Array(account.rawValue.utf8)).first
            case .none: try txn.query(AccessActivityAccountlessCount.rows, NoBindings()).first
            }
        }
        return Int(count ?? 0)
    }

    /// Writes the file's identity if it is missing, with the `history_reset` row in the same transaction when the file
    /// succeeds a damaged one (11): the pane then says what was lost. Every first write of an identity goes through
    /// here, and so does every activity insert, so no row of a recreated file exists without the reset row before it,
    /// and a kill between the recreation and the row leaves the identity unwritten for the next start to write both.
    package func recordHistoryResetIfDue() async throws(StoreFailure) {
        let fresh = RuntimeRandom.sixteenBytes()
        let lineage = lineage
        try await database.write { txn throws(StoreFailure) in
            try Self.ensureIdentity(&txn, fresh: fresh, lineage: lineage)
        }
    }

    /// Inserts the file identity `fresh` when the file has none, and with it, in a file that succeeds a damaged one,
    /// the `history_reset` row (11).
    static func ensureIdentity(_ txn: inout DatabaseTransaction, fresh: [UInt8], lineage: AgentFileLineage) throws(StoreFailure) {
        try txn.execute(AgentFileStatement.insertIfMissing, fresh)
        guard try txn.changes() == 1, lineage == .succeedsDamagedFile, try txn.query(AccessActivityResetQuery.exists, NoBindings()).isEmpty else {
            return
        }
        try txn.execute(AccessActivityInsert.row, ActivityBinding.reset.parameters)
    }

    /// Whether control request `id` was already applied to this file.
    package func controlApplied(_ id: ControlRequestID) async throws(StoreFailure) -> Bool {
        try await database.read { txn throws(StoreFailure) in
            try !txn.query(AccessControlAppliedQuery.one, id.bytes).isEmpty
        }
    }

    /// Applies a clear or forget request once (11): in one transaction it checks that the request names this file's
    /// identity (a request made against an older, recreated file erases nothing), records the id in
    /// `access_control_applied` and deletes what the request names. A clear deletes the rows of `covered`, the accounts
    /// whose MAC verified, and the account-less rows when `accountless` says so (11: only with a request that verified
    /// for at least one account); a forget deletes everything but the reset row; a forget of one client deletes its
    /// request rows. A clear and a forget then leave one entry saying so, dated `at`. The caller
    /// (`AccessControlApplier`) has checked the MACs and the module generation.
    package func applyControl(
        _ request: ControlRequest, covered: Set<AccountKey>, accountless: Bool, at: ServerInstant? = nil
    ) async throws(StoreFailure) -> ControlApplyOutcome {
        let accounts = covered.map { Array($0.rawValue.utf8) }
        let named: AgentFileID
        switch request.action {
        case .stepAnswer:
            return .notAControl
        case .clearActivity(let file, _), .forgetAll(let file), .forgetClient(let file, _):
            named = file
        }
        let fresh = RuntimeRandom.sixteenBytes()
        let lineage = lineage
        return try await database.write { txn throws(StoreFailure) in
            try Self.ensureIdentity(&txn, fresh: fresh, lineage: lineage)
            guard try txn.query(AgentFileQuery.current, NoBindings()).first == named.bytes else {
                return .otherFile
            }
            guard try txn.query(AccessControlAppliedQuery.one, request.id.bytes).isEmpty else {
                return .alreadyApplied
            }
            try txn.execute(AccessControlAppliedInsert.row, request.id.bytes)
            switch request.action {
            case .stepAnswer:
                break
            case .clearActivity(_, let before):
                for account in accounts {
                    try txn.execute(AccessActivityClear.accountBefore, .accountBefore(account, before))
                }
                if accountless {
                    try txn.execute(AccessActivityClear.accountlessBefore, .accountlessBefore(before))
                }
                try txn.execute(AccessActivityInsert.row, ActivityBinding.marker(.historyCleared, at: at).parameters)
            case .forgetClient(_, let client):
                try txn.execute(AccessRequestForget.macs, client.bytes)
                try txn.execute(AccessRequestForget.row, client.bytes)
            case .forgetAll:
                try txn.execute(AccessActivityClear.everything, .everything)
                try txn.execute(AccessActivityInsertClear.all, NoBindings())
                try txn.execute(AccessRequestClear.rows, NoBindings())
                try txn.execute(AccessRequestClear.macs, NoBindings())
                try txn.execute(AccessQuotaClear.all, NoBindings())
                try txn.execute(AccessForget.steps, NoBindings())
                try txn.execute(AccessStepDisplayTrim.orphans, NoBindings())
                try txn.execute(AccessForget.operations, NoBindings())
                try txn.execute(AccessActivityInsert.row, ActivityBinding.marker(.appsForgotten, at: at).parameters)
            }
            return .applied
        }
    }

    /// The agent start's housekeeping of the activity log (11), before the server takes calls: the `history_reset` row
    /// when the file succeeds a damaged one, and the deletion of the rows of every account that left the registry while the
    /// agent was not running. The agent's composition calls it once per start (W12.7e wires it).
    package func startActivityLog(registered: Set<AccountKey>) async throws(StoreFailure) {
        try await recordHistoryResetIfDue()
        _ = try await deleteActivity(ofAccountsNotIn: registered)
    }

    /// Deletes the rows of every account not in `registered` (11: the rows of an account that left the registry go at
    /// the next agent start), with their insert counts; answers how many accounts' rows went.
    package func deleteActivity(ofAccountsNotIn registered: Set<AccountKey>) async throws(StoreFailure) -> Int {
        let kept = Set(registered.map { Array($0.rawValue.utf8) })
        return try await database.write { txn throws(StoreFailure) in
            let present = try txn.query(AccessActivityAccounts.distinct, NoBindings())
            let departed = present.filter { !kept.contains($0) }
            for account in departed {
                try txn.execute(AccessActivityAccountDelete.rows, account)
                try txn.execute(AccessActivityInsertCount.forget, account)
            }
            return departed.count
        }
    }

    /// Prunes `record`'s bounds after its insert: the account-less cap at every account-less insert; an account's row and
    /// age bounds at every `activityPruneInterval`th insert of that account, counted per account so another account's
    /// inserts never postpone it.
    private static func prune(_ txn: inout DatabaseTransaction, after record: ActivityRecord) throws(StoreFailure) {
        guard let account = record.account else {
            try txn.execute(AccessActivityPrune.accountless, .accountless(Int64(maximumAccountlessActivity)))
            return
        }
        let key = Array(account.rawValue.utf8)
        try txn.execute(AccessActivityInsertCount.bump, key)
        guard let inserts = try txn.query(AccessActivityInsertQuery.of, key).first, inserts % activityPruneInterval == 0 else {
            return
        }
        try txn.execute(AccessActivityPrune.accountRows, .accountRows(key, key, Int64(maximumActivityPerAccount)))
        if let at = record.at {
            try txn.execute(AccessActivityPrune.accountAge, .accountAge(key, at.milliseconds - activityRetention))
        }
    }
}

/// The per-account insert counts of `access_activity_inserts` (11).
enum AccessActivityInsertCount: StoreStatement {
    /// Counts one more insert of an account.
    case bump
    /// Forgets one account's count.
    case forget

    /// The account key.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .bump:
            "INSERT INTO access_activity_inserts (account_key, inserts) VALUES (?, 1) ON CONFLICT (account_key) DO UPDATE SET inserts = inserts + 1"
        case .forget: "DELETE FROM access_activity_inserts WHERE account_key = ?"
        }
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Forgets every insert count (Forget All Apps).
enum AccessActivityInsertClear: StoreStatement {
    /// Every count.
    case all

    /// None.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM access_activity_inserts" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// One account's insert count.
enum AccessActivityInsertQuery: StoreQuery {
    /// The count.
    case of

    /// The account key.
    typealias Bindings = [UInt8]
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT inserts FROM access_activity_inserts WHERE account_key = ?" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// The accounts with activity rows.
enum AccessActivityAccounts: StoreQuery {
    /// Each account once.
    case distinct

    /// None.
    typealias Bindings = NoBindings
    /// An account key.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT DISTINCT account_key FROM access_activity WHERE account_key IS NOT NULL" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Deletes one account's rows.
enum AccessActivityAccountDelete: StoreStatement {
    /// Every row of the account.
    case rows

    /// The account key.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString { "DELETE FROM access_activity WHERE account_key = ?" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// One activity row to write (agent access 11): only Fabric-generated values, never text from a request.
package struct ActivityRecord: Sendable, Hashable {
    /// The client.
    package let client: ClientKey
    /// The account, or `nil` for an unapproved client's refusal or an approval event of several accounts.
    package let account: AccountKey?
    /// The catalog's tool name, or `push`; `nil` for an approval event.
    package let tool: String?
    /// The outcome.
    package let outcome: ActivityOutcome
    /// The operation of a command tool's call.
    package let operation: CommandID?
    /// When, on the account's homeserver clock; `nil` when unknown (an account-less row).
    package let at: ServerInstant?

    /// A record.
    package init(client: ClientKey, account: AccountKey?, tool: String?, outcome: ActivityOutcome, operation: CommandID?, at: ServerInstant?) {
        self.client = client
        self.account = account
        self.tool = tool
        self.outcome = outcome
        self.operation = operation
        self.at = at
    }
}

/// A row's outcome (agent access 11).
package enum ActivityOutcome: Sendable, Hashable {
    /// The call succeeded.
    case succeeded
    /// The call answered while it still needs something from the client: a confirmation or a step URL it asked for.
    case pending
    /// The call answered with an operation not finished yet (queued, running, waiting); the agent's `ActivitySettler`
    /// sets how it ended.
    case inProgress
    /// The call's action waits for the user's approval in Fabric's step sheet; the settler sets how it ended.
    case asked
    /// The operation was cancelled.
    case cancelled
    /// The action the user was asked about was not done: refused, not answered in time, or withdrawn.
    case notDone(StepEnd)
    /// The user's answer to an ask, its own entry at the time of the answer: allowed or refused.
    case answer(allowed: Bool)
    /// Failed with a `ToolError` code.
    case failed(code: String)
    /// Refused before running (approval, scope, gate, rate, encrypted conversations excluded, file location).
    case refused(code: String)
    /// Counted reads or pushes.
    case counted
    /// An approval event the agent observed (`approved`, `widened`, `narrowed`, `accounts_changed`, `revoked`,
    /// `denied`), with the client's access after it while it holds a grant.
    case approval(event: String, scope: AccessScope?)
    /// The file was recreated and older history lost.
    case historyReset
    /// Clear History… was applied: the person cleared the log before this entry.
    case historyCleared
    /// Forget All Apps… was applied: the person forgot every app.
    case appsForgotten

    /// The stored text.
    package var text: String {
        switch self {
        case .succeeded: "succeeded"
        case .pending: "pending"
        case .inProgress: "in_progress"
        case .asked: "asked"
        case .cancelled: "cancelled"
        case .notDone(let end): "not_done:\(end.rawValue)"
        case .answer(let allowed): allowed ? "answer:allowed" : "answer:refused"
        case .failed(let code): "failed:\(code)"
        case .refused(let code): "refused:\(code)"
        case .counted: "counted"
        case .approval(let event, .none): "approval:\(event)"
        case .approval(let event, .some(let scope)): "approval:\(event):\(scope.rawValue)"
        case .historyReset: "history_reset"
        case .historyCleared: "history_cleared"
        case .appsForgotten: "apps_forgotten"
        }
    }

    /// The outcome of stored `text`, `nil` for one this build does not know.
    package init?(text: String) {
        switch text {
        case "succeeded": self = .succeeded
        case "pending": self = .pending
        case "in_progress": self = .inProgress
        case "asked": self = .asked
        case "cancelled": self = .cancelled
        case "answer:allowed": self = .answer(allowed: true)
        case "answer:refused": self = .answer(allowed: false)
        case "counted": self = .counted
        case "history_reset": self = .historyReset
        case "history_cleared": self = .historyCleared
        case "apps_forgotten": self = .appsForgotten
        default:
            if text.hasPrefix("failed:") {
                self = .failed(code: String(text.dropFirst(7)))
            } else if text.hasPrefix("refused:") {
                self = .refused(code: String(text.dropFirst(8)))
            } else if text.hasPrefix("not_done:"), let end = StepEnd(rawValue: String(text.dropFirst(9))) {
                self = .notDone(end)
            } else if text.hasPrefix("approval:") {
                let parts = text.dropFirst(9).split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                self = .approval(event: String(parts[0]), scope: parts.count > 1 ? AccessScope(rawValue: String(parts[1])) : nil)
            } else {
                return nil
            }
        }
    }
}

/// How an action the user was asked about ended without being done (agent access 4.7, 11).
package enum StepEnd: String, Sendable, Hashable, CaseIterable {
    /// The user refused it.
    case refused
    /// Nobody answered before the step lapsed.
    case timedOut = "timed_out"
    /// The client cancelled it, or a change of its access withdrew it, before it was allowed.
    case withdrawn
}

/// Refusals of one client, tool and outcome counted in memory, written together as one account-less row's count
/// (agent access 11): such a row has no account, no hour and no conversation; its time is the last write's.
package struct AccountlessCount: Sendable, Hashable {
    /// The row: a client, a tool and an outcome, with no account and no time.
    let record: ActivityRecord
    /// How many to add, at least 1.
    let count: Int64

    /// `count` refusals of `client`'s calls of `tool` answered `outcome`, the last at `at` (a registered account's
    /// homeserver time, `nil` while none is known); `nil` for a count below 1.
    package init?(client: ClientKey, tool: String, outcome: ActivityOutcome, count: Int64, at: ServerInstant? = nil) {
        guard count >= 1 else {
            return nil
        }
        record = ActivityRecord(client: client, account: nil, tool: tool, outcome: outcome, operation: nil, at: at)
        self.count = count
    }
}

/// The aggregation key of a counted row: client, account, tool, outcome, hour and a keyed digest of the conversation,
/// so the unsealed column never names whom the user talks to (agent access 11).
package struct ActivityAggregate: Sendable, Hashable {
    /// The key's text.
    package let text: String

    /// The key of `record` in hour `hour` (the record's `at` / 3,600,000, or `nil` when unknown) for the conversation
    /// digest `conversation` (hex of a keyed digest, or `nil` for none).
    package init(_ record: ActivityRecord, conversation: String?) {
        /// The hour on the homeserver's clock, or `-` when unknown.
        let hour = record.account == nil ? "-" : record.at.map { String($0.milliseconds / 3_600_000) } ?? "-"
        text = [record.client.hex, record.account?.rawValue ?? "-", record.tool ?? "-", record.outcome.text, hour, conversation ?? "-"]
            .joined(separator: "|")
    }
}

/// One activity row as read.
package struct StoredActivity: Sendable, Equatable, SQLRowDecodable {
    /// The row's seq.
    package let seq: Int64
    /// When, on the account's homeserver clock.
    package let at: ServerInstant?
    /// The client, absent only for the reset row.
    package let client: ClientKey?
    /// The account.
    package let account: AccountKey?
    /// The tool.
    package let tool: String?
    /// The outcome, `nil` for one this build does not know.
    package let outcome: ActivityOutcome?
    /// The count.
    package let count: Int64
    /// The sealed detail.
    package let detail: SealedBlob?

    /// Decodes `seq, at, client_key, account_key, tool, outcome, count, detail`.
    package init(row cursor: borrowing RowCursor) throws(StoreFailure) {
        seq = try cursor.int64(0)
        at = try cursor.optionalInt64(1).map(ServerInstant.init(milliseconds:))
        client = try cursor.optionalBlob(2).flatMap { try? ClientKey(bytes: $0) }
        account = try cursor.optionalBlob(3).flatMap { try? AccountKey(String(decoding: $0, as: UTF8.self)) }
        tool = try cursor.optionalText(4)
        outcome = ActivityOutcome(text: try cursor.text(5))
        count = try cursor.int64(6)
        detail = try cursor.optionalBlob(7).map(SealedBlob.init(bytes:))
    }
}

/// The sealed column of activity details: associated data `agent|access_activity|detail|<seq>` (11).
extension SealedColumn {
    /// `agent.access_activity.detail`.
    package static let activityDetail = SealedColumn(module: .agentStatus, table: "access_activity", column: "detail")
}

/// One activity row's columns.
struct ActivityBinding: Sendable {
    /// The reset row.
    static let reset = ActivityBinding(at: nil, client: nil, account: nil, tool: nil, outcome: ActivityOutcome.historyReset.text, operation: nil, aggregate: nil)

    /// The entry a clear or a forget leaves, of no client and no account, dated `at`.
    static func marker(_ outcome: ActivityOutcome, at: ServerInstant?) -> ActivityBinding {
        ActivityBinding(at: at?.milliseconds, client: nil, account: nil, tool: nil, outcome: outcome.text, operation: nil, aggregate: nil)
    }

    /// The columns.
    let at: Int64?
    /// The client.
    let client: [UInt8]?
    /// The account.
    let account: [UInt8]?
    /// The tool.
    let tool: String?
    /// The outcome.
    let outcome: String
    /// The operation.
    let operation: [UInt8]?
    /// The aggregation key.
    let aggregate: String?

    /// The columns of `record`.
    init(_ record: ActivityRecord, aggregate: String?) {
        self.init(
            at: record.at?.milliseconds, client: record.client.bytes, account: record.account.map { Array($0.rawValue.utf8) }, tool: record.tool,
            outcome: record.outcome.text, operation: record.operation?.bytes, aggregate: aggregate)
    }

    /// Columns from their values.
    private init(at: Int64?, client: [UInt8]?, account: [UInt8]?, tool: String?, outcome: String, operation: [UInt8]?, aggregate: String?) {
        self.at = at
        self.client = client
        self.account = account
        self.tool = tool
        self.outcome = outcome
        self.operation = operation
        self.aggregate = aggregate
    }

    /// The insert's parameters.
    var parameters: AccessActivityInsert.Bindings {
        Parameters(at, at.map { $0 / 3_600_000 }, client, account, tool, outcome, operation, aggregate)
    }
}

/// Inserts one activity row.
enum AccessActivityInsert: StoreStatement {
    /// A listed row.
    case row
    /// A counted row: inserted with count 1, or its count raised.
    case counted

    /// At, hour, client, account, tool, outcome, operation, aggregate.
    typealias Bindings = Parameters<Int64?, Int64?, [UInt8]?, [UInt8]?, String?, String, [UInt8]?, String?>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .row:
            """
            INSERT INTO access_activity (at, hour_bucket, client_key, account_key, tool, outcome, operation, aggregate)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """
        case .counted:
            """
            INSERT INTO access_activity (at, hour_bucket, client_key, account_key, tool, outcome, operation, aggregate)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT (aggregate) DO UPDATE SET count = count + 1, at = COALESCE(excluded.at, at)
            """
        }
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Adds a count to an account-less counted row.
enum AccessActivityAdd: StoreStatement {
    /// Inserted with the count, or the count added.
    case counts

    /// At, hour, client, account, tool, outcome, operation, aggregate, count.
    typealias Bindings = Parameters<Int64?, Int64?, [UInt8]?, [UInt8]?, String?, String, [UInt8]?, String?, Int64>

    /// The parameters of `row` with `count`.
    static func bindings(_ row: ActivityBinding, count: Int64) -> Bindings {
        Parameters(row.at, row.at.map { $0 / 3_600_000 }, row.client, row.account, row.tool, row.outcome, row.operation, row.aggregate, count)
    }

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO access_activity (at, hour_bucket, client_key, account_key, tool, outcome, operation, aggregate, count)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT (aggregate) DO UPDATE SET count = count + excluded.count, at = COALESCE(excluded.at, at)
        """
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// The count of the row of one aggregation key.
enum AccessActivityAggregateCount: StoreQuery {
    /// The query.
    case of

    /// The key.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count FROM access_activity WHERE aggregate = ?" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// The rowid of the last insert.
enum LastInsertQuery: StoreQuery {
    /// The query.
    case rowid

    /// None.
    typealias Bindings = NoBindings
    /// The rowid.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT last_insert_rowid()" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Sets a row's sealed detail.
enum AccessActivityDetail: StoreStatement {
    /// The update.
    case set

    /// Detail, seq.
    typealias Bindings = Parameters<[UInt8], Int64>

    /// The SQL.
    var sql: StaticString { "UPDATE access_activity SET detail = ? WHERE seq = ?" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Deletes one client's request row and its MACs (Remove…, agent access 4.6).
enum AccessRequestForget: StoreStatement {
    /// The row.
    case row
    /// Its MACs.
    case macs

    /// The client's key.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .row: "DELETE FROM access_request WHERE client_key = ?"
        case .macs: "DELETE FROM access_request_mac WHERE client_key = ?"
        }
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// The rows after a seq.
enum AccessActivityQuery: StoreQuery {
    /// The query.
    case after

    /// Seq, limit.
    typealias Bindings = Parameters<Int64, Int64>
    /// The row.
    typealias Row = StoredActivity

    /// The SQL.
    var sql: StaticString {
        "SELECT seq, at, client_key, account_key, tool, outcome, count, detail FROM access_activity WHERE seq > ? ORDER BY seq LIMIT ?"
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// The rows before a seq, newest first: every client's, or one client's.
enum AccessActivityNewest: StoreQuery {
    /// Every client's rows.
    case all
    /// One client's rows.
    case ofClient

    /// Seq and limit, with the client's key between them for `ofClient`.
    typealias Bindings = AccessActivityNewestBindings
    /// The row.
    typealias Row = StoredActivity

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .all:
            "SELECT seq, at, client_key, account_key, tool, outcome, count, detail FROM access_activity WHERE seq < ? ORDER BY seq DESC LIMIT ?"
        case .ofClient:
            "SELECT seq, at, client_key, account_key, tool, outcome, count, detail FROM access_activity WHERE seq < ? AND client_key = ? ORDER BY seq DESC LIMIT ?"
        }
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// The bindings of `AccessActivityNewest`.
package enum AccessActivityNewestBindings: SQLBindable {
    /// Seq and limit.
    case all(Int64, Int64)
    /// Seq, client key and limit.
    case ofClient(Int64, [UInt8], Int64)

    /// Binds the values in order.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .all(let seq, let limit): try Parameters(seq, limit).bind(to: &cursor)
        case .ofClient(let seq, let client, let limit): try Parameters(seq, client, limit).bind(to: &cursor)
        }
    }
}

/// The newest time of each client's timed rows.
enum AccessActivityLastUsed: StoreQuery {
    /// One row per client.
    case perClient

    /// None.
    typealias Bindings = NoBindings
    /// A client and its newest time.
    typealias Row = AccessActivityLastUsedRow

    /// The SQL.
    var sql: StaticString { "SELECT client_key, MAX(at) FROM access_activity WHERE client_key IS NOT NULL AND at IS NOT NULL GROUP BY client_key" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// A client's newest activity time.
struct AccessActivityLastUsedRow: Sendable, SQLRowDecodable {
    /// The client's key.
    let client: [UInt8]
    /// Milliseconds on the account's homeserver clock.
    let at: Int64

    /// Decodes `client_key, MAX(at)`.
    init(row cursor: borrowing RowCursor) throws(StoreFailure) {
        client = try cursor.blob(0)
        at = try cursor.int64(1)
    }
}

/// The row count of one account.
enum AccessActivityCount: StoreQuery {
    /// The rows of one account.
    case account

    /// The account key.
    typealias Bindings = [UInt8]
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM access_activity WHERE account_key = ?" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// The count of the account-less rows but the reset row.
enum AccessActivityAccountlessCount: StoreQuery {
    /// The rows.
    case rows

    /// None.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM access_activity WHERE account_key IS NULL AND client_key IS NOT NULL" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Whether the reset row exists.
enum AccessActivityResetQuery: StoreQuery {
    /// The query.
    case exists

    /// None.
    typealias Bindings = NoBindings
    /// The seq.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT seq FROM access_activity WHERE outcome = 'history_reset' LIMIT 1" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// The bounds of 11.
enum AccessActivityPrune: StoreStatement {
    /// Keeps the newest `?` rows of one account.
    case accountRows
    /// Deletes one account's rows older than a bound.
    case accountAge
    /// Keeps the newest `?` account-less rows (the reset row is never pruned).
    case accountless

    /// The SQL's parameters, per case.
    typealias Bindings = ActivityPruneBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .accountRows:
            """
            DELETE FROM access_activity WHERE account_key = ? AND seq <= coalesce(
            (SELECT seq FROM access_activity WHERE account_key = ? ORDER BY seq DESC LIMIT 1 OFFSET ?), -1)
            """
        case .accountAge:
            "DELETE FROM access_activity WHERE account_key = ? AND at < ?"
        case .accountless:
            """
            DELETE FROM access_activity WHERE account_key IS NULL AND client_key IS NOT NULL AND seq <= coalesce(
            (SELECT seq FROM access_activity WHERE account_key IS NULL AND client_key IS NOT NULL ORDER BY seq DESC LIMIT 1 OFFSET ?), -1)
            """
        }
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// The parameters of `AccessActivityPrune`, one shape per case.
package enum ActivityPruneBindings: SQLBindable {
    /// Account, account, count.
    case accountRows([UInt8], [UInt8], Int64)
    /// Account, bound.
    case accountAge([UInt8], Int64)
    /// Count.
    case accountless(Int64)

    /// Binds the case's values in order.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .accountRows(let account, let again, let count): try Parameters(account, again, count).bind(to: &cursor)
        case .accountAge(let account, let bound): try Parameters(account, bound).bind(to: &cursor)
        case .accountless(let count): try count.bind(to: &cursor)
        }
    }
}

/// Clears of 11's requests.
enum AccessActivityClear: StoreStatement {
    /// One account's rows below a seq.
    case accountBefore
    /// The account-less rows below a seq (never the reset row).
    case accountlessBefore
    /// Every row but the reset row.
    case everything

    /// The SQL's parameters, per case.
    typealias Bindings = ActivityClearBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .accountBefore: "DELETE FROM access_activity WHERE account_key = ? AND seq < ?"
        case .accountlessBefore: "DELETE FROM access_activity WHERE account_key IS NULL AND client_key IS NOT NULL AND seq < ?"
        case .everything: "DELETE FROM access_activity WHERE outcome <> 'history_reset'"
        }
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// The parameters of `AccessActivityClear`, one shape per case.
package enum ActivityClearBindings: SQLBindable {
    /// Account, seq.
    case accountBefore([UInt8], Int64)
    /// Seq.
    case accountlessBefore(Int64)
    /// None.
    case everything

    /// Binds the case's values in order.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .accountBefore(let account, let seq): try Parameters(account, seq).bind(to: &cursor)
        case .accountlessBefore(let seq): try seq.bind(to: &cursor)
        case .everything: break
        }
    }
}

/// Forget All Apps' deletes of the steps and the operation index.
enum AccessForget: StoreStatement {
    /// Every step.
    case steps
    /// Every operation index row.
    case operations

    /// None.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .steps: "DELETE FROM access_step"
        case .operations: "DELETE FROM access_operation"
        }
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Whether a control request was applied.
enum AccessControlAppliedQuery: StoreQuery {
    /// The query.
    case one

    /// The request id.
    typealias Bindings = [UInt8]
    /// The id.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT request_id FROM access_control_applied WHERE request_id = ?" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Records an applied control request.
enum AccessControlAppliedInsert: StoreStatement {
    /// The insert.
    case row

    /// The request id.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString { "INSERT INTO access_control_applied (request_id) VALUES (?)" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// What applying one clear or forget request did (agent access 11).
package enum ControlApplyOutcome: Sendable, Hashable {
    /// Applied now, its id recorded.
    case applied
    /// Its id was applied before; nothing changed.
    case alreadyApplied
    /// It names another `agent.sqlite` file (one before a recreate); nothing changed.
    case otherFile
    /// It is a step answer, which the step runner reads; nothing changed.
    case notAControl
}

internal import FabricCore
package import FabricNotify
package import FabricStore
internal import os

/// The `health_notice` rows of `agent.sqlite` (PN 1.10.2): what the agent's `HealthNoticer` last showed per scope.
///
/// The rows only say what was shown; the delivered list, read first, decides (PN 1.8.3 read order), so a recreated or
/// rolled-back file never re-alerts. A row this build cannot read (a scope code or problem text a newer build wrote,
/// or bytes that are not an account key) is left out of the records rather than read as corruption (backbone 3.8),
/// and the delivered list corrects whatever it said.
///
/// ```swift
/// let records = try await store.healthNoticeRecords()
/// try await store.writeHealthNoticeRecords(plan.records)
/// ```
extension AgentStatusStore {
    /// Every readable `health_notice` row.
    package func healthNoticeRecords() async throws(StoreFailure) -> [HealthNoticeRecord] {
        let rows = try await database.read { txn throws(StoreFailure) in
            try txn.query(HealthNoticeQuery.all, NoBindings())
        }
        return rows.compactMap { row in
            guard let record = row.record else {
                Log.notifications.notice("a health_notice row of another build was left unread")
                return nil
            }
            return record
        }
    }

    /// Writes `records`, one row per scope, in one transaction.
    package func writeHealthNoticeRecords(_ records: [HealthNoticeRecord]) async throws(StoreFailure) {
        guard !records.isEmpty else {
            return
        }
        var bindings: [HealthNoticeBindings] = []
        for record in records {
            guard let identifier = try? NotificationIdentifier.health(record.scope) else {
                Log.notifications.fault("a health-notice scope has no identifier; its record is not written")
                continue
            }
            bindings.append(HealthNoticeBindings(record: record, identifier: identifier))
        }
        let rows = bindings
        try await database.write { txn throws(StoreFailure) in
            for binding in rows {
                try txn.execute(
                    HealthNoticeStatement.upsert,
                    Parameters(binding.identifier.rawValue, binding.scopeCode, binding.accountKey, binding.problem, binding.shown))
            }
        }
    }
}

/// The values one `health_notice` row is written from.
private struct HealthNoticeBindings: Sendable {
    /// `identifier`.
    let identifier: NotificationIdentifier
    /// `scope`: 1 agent, 2 account.
    let scopeCode: Int64
    /// `account_key`, present exactly for an account scope (the table's CHECK).
    let accountKey: [UInt8]?
    /// `problem`.
    let problem: String
    /// `shown`.
    let shown: Int64

    /// The bindings of `record` under `identifier`.
    init(record: HealthNoticeRecord, identifier: NotificationIdentifier) {
        self.identifier = identifier
        switch record.scope {
        case .agent:
            scopeCode = HealthNoticeScopeCode.agent.rawValue
            accountKey = nil
        case .account(let key):
            scopeCode = HealthNoticeScopeCode.account.rawValue
            accountKey = Array(key.rawValue.utf8)
        }
        problem = record.problem.rawValue
        shown = record.state.rawValue
    }
}

/// `health_notice.scope`.
private enum HealthNoticeScopeCode: Int64 {
    /// The agent itself.
    case agent = 1
    /// One account.
    case account = 2
}

/// One `health_notice` row as stored, decoded into a record only when this build knows every value in it.
struct HealthNoticeRow: Sendable, SQLRowDecodable {
    /// `scope`.
    let scope: Int64
    /// `account_key`.
    let accountKey: [UInt8]?
    /// `problem`.
    let problem: String
    /// `shown`.
    let shown: Int64

    /// Decodes `scope, account_key, problem, shown`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        scope = try row.int64(0)
        accountKey = try row.optionalBlob(1)
        problem = try row.text(2)
        shown = try row.int64(3)
    }

    /// The record, absent when a value is one this build does not know.
    var record: HealthNoticeRecord? {
        guard let state = HealthNoticeState(rawValue: shown), let code = try? HealthProblemCode(problem) else {
            return nil
        }
        let scope: HealthScope
        switch (HealthNoticeScopeCode(rawValue: self.scope), accountKey) {
        case (.agent?, .none):
            scope = .agent
        case (.account?, .some(let bytes)):
            guard let key = try? AccountKey(String(decoding: bytes, as: UTF8.self)) else {
                return nil
            }
            scope = .account(key)
        case (.agent?, .some), (.account?, .none), (nil, _):
            return nil
        }
        return HealthNoticeRecord(scope: scope, problem: code, state: state)
    }
}

/// Writes of `health_notice`.
enum HealthNoticeStatement: StoreStatement {
    /// Inserts or replaces one scope's row.
    case upsert

    /// Identifier, scope code, account key, problem, shown.
    typealias Bindings = Parameters<String, Int64, [UInt8]?, String, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO health_notice (identifier, scope, account_key, problem, shown) VALUES (?, ?, ?, ?, ?)
        ON CONFLICT (identifier) DO UPDATE SET scope = excluded.scope, account_key = excluded.account_key, problem = excluded.problem,
          shown = excluded.shown
        """
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Reads of `health_notice`.
enum HealthNoticeQuery: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = HealthNoticeRow

    /// The SQL.
    var sql: StaticString { "SELECT scope, account_key, problem, shown FROM health_notice ORDER BY identifier" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

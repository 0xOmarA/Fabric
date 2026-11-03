package import FabricCore
package import FabricStore

/// The `access_quota` rows of `agent.sqlite` (agent access 12.1): each client's daily quotas per account, kept across
/// restarts. A day is a day of the account's homeserver clock (Law 14: no local instant is persisted), so a quota
/// resets when that clock enters a new day, and a client cannot reset one by restarting the agent or moving the Mac's
/// clock.
///
/// ```swift
/// switch try await store.chargeAccessQuota(QuotaCharge(client: c, account: a, quota: .sends, amount: 1, limit: 1_000, at: now)) {
/// case .charged: submit()
/// case .exhausted(let resetsAt): refuse(until: resetsAt)
/// }
/// ```
extension AgentStatusStore {
    /// Charges `charge` in one transaction: the day's use moves by its amount when that stays within the limit, and a
    /// new day starts from zero.
    package func chargeAccessQuota(_ charge: QuotaCharge) async throws(StoreFailure) -> QuotaOutcome {
        let day = QuotaDay(charge.at)
        let key = Parameters(charge.client.bytes, Array(charge.account.rawValue.utf8), charge.quota.rawValue)
        return try await database.write { txn throws(StoreFailure) in
            let stored = try txn.query(AccessQuotaQuery.one, key).first
            let used = stored.map { $0.day == day.number ? $0.used : 0 } ?? 0
            guard charge.amount <= charge.limit - used else {
                return .exhausted(resetsAt: day.next)
            }
            try txn.execute(
                AccessQuotaStatement.upsert,
                Parameters(charge.client.bytes, Array(charge.account.rawValue.utf8), charge.quota.rawValue, day.number, used + charge.amount))
            return .charged(remaining: charge.limit - used - charge.amount)
        }
    }

    /// What `client` used of `quota` on `account` on the day of `at`.
    package func accessQuotaUse(client: ClientKey, account: AccountKey, quota: DailyQuota, at: ServerInstant) async throws(StoreFailure) -> Int64 {
        let day = QuotaDay(at)
        let stored = try await database.read { txn throws(StoreFailure) in
            try txn.query(AccessQuotaQuery.one, Parameters(client.bytes, Array(account.rawValue.utf8), quota.rawValue)).first
        }
        return stored.map { $0.day == day.number ? $0.used : 0 } ?? 0
    }
}

/// A daily quota of agent access 12.1, by its stored name.
package enum DailyQuota: String, Sendable, Hashable, CaseIterable {
    /// 1,000 sends a day.
    case sends = "send"
    /// 10 new conversations a day.
    case newConversations = "newConversation"
    /// 200 MiB of files read from this Mac a day.
    case uploadBytes = "upload_bytes"
}

/// One charge of a daily quota.
package struct QuotaCharge: Sendable, Hashable {
    /// The client.
    package let client: ClientKey
    /// The account.
    package let account: AccountKey
    /// The quota.
    package let quota: DailyQuota
    /// How much is charged (1 per call, or a file's bytes).
    package let amount: Int64
    /// The day's limit.
    package let limit: Int64
    /// When, on the account's homeserver clock.
    package let at: ServerInstant

    /// A charge.
    package init(client: ClientKey, account: AccountKey, quota: DailyQuota, amount: Int64, limit: Int64, at: ServerInstant) {
        self.client = client
        self.account = account
        self.quota = quota
        self.amount = amount
        self.limit = limit
        self.at = at
    }
}

/// What a charge did.
package enum QuotaOutcome: Sendable, Hashable {
    /// Charged; this much of the day's limit is left.
    case charged(remaining: Int64)
    /// Not charged: the day's limit would be passed; the quota resets at the next day.
    case exhausted(resetsAt: ServerInstant)
}

/// A day of the homeserver's clock.
struct QuotaDay {
    /// Milliseconds in a day.
    static let length: Int64 = 86_400_000

    /// The day's number since the epoch.
    let number: Int64

    /// The day of `instant`.
    init(_ instant: ServerInstant) {
        number = instant.milliseconds >= 0 ? instant.milliseconds / Self.length : (instant.milliseconds - Self.length + 1) / Self.length
    }

    /// The first instant of the next day.
    var next: ServerInstant {
        ServerInstant(milliseconds: (number + 1) * Self.length)
    }
}

/// One `access_quota` row's day and use.
struct AccessQuotaRow: Sendable, SQLRowDecodable {
    /// The day.
    let day: Int64
    /// The use.
    let used: Int64

    /// Decodes `day, used`.
    init(row cursor: borrowing RowCursor) throws(StoreFailure) {
        day = try cursor.int64(0)
        used = try cursor.int64(1)
    }
}

/// Reads one quota row.
enum AccessQuotaQuery: StoreQuery {
    /// The row of one client, account and quota.
    case one

    /// Client, account, quota.
    typealias Bindings = Parameters<[UInt8], [UInt8], String>
    /// The day and use.
    typealias Row = AccessQuotaRow

    /// The SQL.
    var sql: StaticString { "SELECT day, used FROM access_quota WHERE client_key = ? AND account_key = ? AND class = ?" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Writes one quota row.
enum AccessQuotaStatement: StoreStatement {
    /// Inserts or replaces the row.
    case upsert

    /// Client, account, quota, day, use.
    typealias Bindings = Parameters<[UInt8], [UInt8], String, Int64, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO access_quota (client_key, account_key, class, day, used) VALUES (?, ?, ?, ?, ?)
        ON CONFLICT (client_key, account_key, class) DO UPDATE SET day = excluded.day, used = excluded.used
        """
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Deletes every quota row (Forget All Apps).
enum AccessQuotaClear: StoreStatement {
    /// The delete.
    case all

    /// None.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM access_quota" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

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
        try await database.write { txn throws(StoreFailure) in
            switch try Self.charge(charge, in: &txn) {
            case .within(let remaining): return .charged(remaining: remaining)
            case .over(let resetsAt): return .exhausted(resetsAt: resetsAt)
            }
        }
    }

    /// Charges every charge of `charges` together in one transaction (agent access 5.4: if one is refused, nothing is
    /// submitted, so nothing is charged): every use is checked first (two charges of one quota count together), then
    /// either every day's use moves or none does and the answer is the latest reset among the refused ones.
    package func chargeAccessQuotas(_ charges: [QuotaCharge]) async throws(StoreFailure) -> QuotaBatchOutcome {
        var merged: [QuotaCharge] = []
        for charge in charges {
            if let index = merged.firstIndex(where: { $0.client == charge.client && $0.account == charge.account && $0.quota == charge.quota }) {
                let earlier = merged[index]
                merged[index] = QuotaCharge(
                    client: earlier.client, account: earlier.account, quota: earlier.quota, amount: earlier.amount + charge.amount, limit: earlier.limit,
                    at: earlier.at)
            } else {
                merged.append(charge)
            }
        }
        let batch = merged
        return try await database.write { txn throws(StoreFailure) in
            var refusedUntil: ServerInstant?
            for charge in batch {
                let day = QuotaDay(charge.at)
                if charge.amount > charge.limit - (try Self.used(charge, day: day, in: &txn)) {
                    refusedUntil = max(refusedUntil ?? day.next, day.next)
                }
            }
            if let refusedUntil {
                return .exhausted(resetsAt: refusedUntil)
            }
            for charge in batch {
                _ = try Self.charge(charge, in: &txn)
            }
            return .charged
        }
    }

    /// What `charge`'s quota has used on `day`.
    private static func used(_ charge: QuotaCharge, day: QuotaDay, in txn: inout DatabaseTransaction) throws(StoreFailure) -> Int64 {
        let stored = try txn.query(AccessQuotaQuery.one, Parameters(charge.client.bytes, Array(charge.account.rawValue.utf8), charge.quota.rawValue)).first
        return stored.map { $0.day == day.number ? $0.used : 0 } ?? 0
    }

    /// Gives back `charges` taken for a command that was then not submitted (another call submitted it under the same
    /// name first, or the inbox refused it): each day's use moves back by its amount when the row is still on that day,
    /// never below zero.
    package func refundAccessQuotas(_ charges: [QuotaCharge]) async throws(StoreFailure) {
        try await database.write { txn throws(StoreFailure) in
            for charge in charges {
                let day = QuotaDay(charge.at)
                let key = Parameters(charge.client.bytes, Array(charge.account.rawValue.utf8), charge.quota.rawValue)
                guard let stored = try txn.query(AccessQuotaQuery.one, key).first, stored.day == day.number else {
                    continue
                }
                try txn.execute(
                    AccessQuotaStatement.upsert,
                    Parameters(charge.client.bytes, Array(charge.account.rawValue.utf8), charge.quota.rawValue, day.number, max(0, stored.used - charge.amount)))
            }
        }
    }

    /// One charge inside `txn`.
    private static func charge(_ charge: QuotaCharge, in txn: inout DatabaseTransaction) throws(StoreFailure) -> QuotaStep {
        let day = QuotaDay(charge.at)
        let used = try used(charge, day: day, in: &txn)
        guard charge.amount <= charge.limit - used else {
            return .over(resetsAt: day.next)
        }
        try txn.execute(
            AccessQuotaStatement.upsert,
            Parameters(charge.client.bytes, Array(charge.account.rawValue.utf8), charge.quota.rawValue, day.number, used + charge.amount))
        return .within(remaining: charge.limit - used - charge.amount)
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

/// What a batch of charges did.
package enum QuotaBatchOutcome: Sendable, Hashable {
    /// Every charge was taken.
    case charged
    /// None was taken: at least one would pass its limit; the latest of their resets.
    case exhausted(resetsAt: ServerInstant)
}

/// One charge's result inside a transaction.
private enum QuotaStep {
    /// Taken; this much is left.
    case within(remaining: Int64)
    /// Not taken; the quota resets then.
    case over(resetsAt: ServerInstant)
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

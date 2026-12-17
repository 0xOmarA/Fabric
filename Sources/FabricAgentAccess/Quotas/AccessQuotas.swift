package import FabricCore
package import FabricRuntime
internal import os

/// The daily quotas of agent access 12.1 as the gateway charges them: per client and account, on the day of the
/// account's homeserver clock, persisted so a restart does not reset them. The gateway charges a command's classes
/// together, once it knows the command is new, and gives them back when the command was then not submitted.
package protocol DailyQuotaLedger: Sendable {
    /// Charges one use of each class's daily quota in `classes` together (a class with none is granted): all are
    /// taken, or none is and the answer is the delay until the account's next day.
    func charge(_ classes: [AccessRateClass], client: ClientKey, account: AccountKey) async -> QuotaDecision
    /// Gives back what `receipt` charged.
    func refund(_ receipt: QuotaReceipt) async
}

/// What a charge of a command's daily quotas did (agent access 12.1).
package enum QuotaDecision: Sendable, Hashable {
    /// Every quota was charged; the receipt gives them back.
    case charged(QuotaReceipt)
    /// None was charged: one is spent for the day.
    case refused(retryAfter: Duration)
}

/// What one charge took, so a command that was then not submitted gives it back (agent access 12.1).
package struct QuotaReceipt: Sendable, Hashable {
    package let client: ClientKey
    package let account: AccountKey
    /// The classes charged, those without a daily quota left out.
    package let classes: [AccessRateClass]
    /// When they were charged, on the account's homeserver clock; `nil` when nothing was charged.
    package let at: ServerInstant?

    package init(client: ClientKey, account: AccountKey, classes: [AccessRateClass], at: ServerInstant?) {
        self.client = client
        self.account = account
        self.classes = classes
        self.at = at
    }
}

/// Daily send and conversation quotas follow the account's server clock.
package struct AgentStoreQuotas: DailyQuotaLedger {
    private let store: AgentStatusStore
    /// Each account's homeserver clock.
    private let clock: any AccessServerClock

    package init(store: AgentStatusStore, clock: any AccessServerClock) {
        self.store = store
        self.clock = clock
    }

    /// One use of each class's daily quota in `classes`, all or none.
    package func charge(_ classes: [AccessRateClass], client: ClientKey, account: AccountKey) async -> QuotaDecision {
        let quoted = classes.filter { $0.dailyQuota != nil && Self.quota(of: $0) != nil }
        guard !quoted.isEmpty else {
            return .charged(QuotaReceipt(client: client, account: account, classes: [], at: nil))
        }
        guard case .known(let now) = await clock.now(on: account) else {
            return .refused(retryAfter: .seconds(1))
        }
        let receipt = QuotaReceipt(client: client, account: account, classes: quoted, at: now)
        do {
            switch try await store.chargeAccessQuotas(Self.charges(of: receipt, at: now)) {
            case .charged: return .charged(receipt)
            case .exhausted(let resetsAt): return .refused(retryAfter: .milliseconds(max(1_000, resetsAt.milliseconds - now.milliseconds)))
            }
        } catch {
            Log.agentAccess.error("an agent-access quota could not be charged: \(cases: error)")
            return .refused(retryAfter: .seconds(1))
        }
    }

    /// Gives back what `receipt` charged, on the day it was charged.
    package func refund(_ receipt: QuotaReceipt) async {
        guard let at = receipt.at else {
            return
        }
        do {
            try await store.refundAccessQuotas(Self.charges(of: receipt, at: at))
        } catch {
            Log.agentAccess.error("an agent-access quota could not be given back: \(cases: error)")
        }
    }

    /// The store's charges of `receipt`'s classes at `at`.
    private static func charges(of receipt: QuotaReceipt, at: ServerInstant) -> [QuotaCharge] {
        receipt.classes.compactMap { rateClass in
            guard let limit = rateClass.dailyQuota, let quota = quota(of: rateClass) else {
                return nil
            }
            return QuotaCharge(client: receipt.client, account: receipt.account, quota: quota, amount: 1, limit: limit, at: at)
        }
    }

    /// The stored quota of a class with a daily quota.
    static func quota(of rateClass: AccessRateClass) -> DailyQuota? {
        switch rateClass {
        case .send: .sends
        case .newConversation: .newConversations
        case .read, .homeserverRead, .wait, .membership, .profile, .roomSettings: nil
        }
    }
}

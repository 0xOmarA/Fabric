package import FabricCore
package import FabricRuntime
internal import os

/// The daily quotas of agent access 12.1 as the gateway charges them: per client and account, on the day of the
/// account's homeserver clock, persisted so a restart does not reset them.
package protocol DailyQuotaLedger: Sendable {
    /// Charges one use of `rateClass`'s daily quota (a class with none is granted), or refuses with the delay until the
    /// account's next day.
    func charge(_ rateClass: AccessRateClass, client: ClientKey, account: AccountKey) async -> RateDecision
}

/// The production quotas (agent access 12.1, 7.7): `access_quota` rows of `agent.sqlite` on each account's homeserver
/// clock. It backs the gateway's daily quotas (1,000 sends and 10 new conversations a day) and step 11's `UploadQuota`
/// (200 MiB a day). An account whose homeserver clock is not known yet, or a store that cannot be written, refuses with
/// a one-second retry, since an unknown day cannot be charged and a quota is never skipped.
package struct AgentStoreQuotas: DailyQuotaLedger, UploadQuota {
    /// The daily bytes of files read from this Mac (12.1).
    package static let uploadBytesPerDay: Int64 = 200 * 1_024 * 1_024

    /// The store.
    private let store: AgentStatusStore
    /// Each account's homeserver clock.
    private let clock: any AccessServerClock

    /// Quotas in `store` on `clock`.
    package init(store: AgentStatusStore, clock: any AccessServerClock) {
        self.store = store
        self.clock = clock
    }

    /// One use of `rateClass`'s daily quota.
    package func charge(_ rateClass: AccessRateClass, client: ClientKey, account: AccountKey) async -> RateDecision {
        guard let limit = rateClass.dailyQuota, let quota = Self.quota(of: rateClass) else {
            return .granted
        }
        return await charge(quota, amount: 1, limit: limit, client: client, account: account)
    }

    /// `bytes` of the upload quota (step 11).
    package func charge(bytes: Int64, client: ClientKey, account: AccountKey) async -> RateDecision {
        await charge(.uploadBytes, amount: bytes, limit: Self.uploadBytesPerDay, client: client, account: account)
    }

    /// Charges `amount` of `quota` within `limit`.
    private func charge(_ quota: DailyQuota, amount: Int64, limit: Int64, client: ClientKey, account: AccountKey) async -> RateDecision {
        guard case .known(let now) = clock.now(on: account) else {
            return .refused(retryAfter: .seconds(1))
        }
        do {
            switch try await store.chargeAccessQuota(QuotaCharge(client: client, account: account, quota: quota, amount: amount, limit: limit, at: now)) {
            case .charged: return .granted
            case .exhausted(let resetsAt): return .refused(retryAfter: .milliseconds(max(1_000, resetsAt.milliseconds - now.milliseconds)))
            }
        } catch {
            Log.agentAccess.error("an agent-access quota could not be charged: \(String(describing: error), privacy: .public)")
            return .refused(retryAfter: .seconds(1))
        }
    }

    /// The stored quota of a class with a daily quota.
    static func quota(of rateClass: AccessRateClass) -> DailyQuota? {
        switch rateClass {
        case .send: .sends
        case .newConversation: .newConversations
        case .read, .homeserverRead, .wait, .membership, .profile, .roomSettings, .upload: nil
        }
    }
}

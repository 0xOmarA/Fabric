package import FabricCore
internal import os

/// Records a store's retirement in the registry (EI 1.7, 1.8, 1.11; C30, C59): the custody check's `retired`
/// verdict, or a refresh's definitive answer, moves the account to `retired(reason)` and nothing else happens.
///
/// Retirement never touches the store, its sealing-key item or the caches: the store stays readable for history
/// and byte-identical, and is removed only through the logout journal after the user's consent. The agent may
/// retire only an `active` account; a soft-logged-out account is retired by the app (its continuity check). A
/// lost compare-and-set re-reads the row and re-decides, so two processes reaching the same verdict write it
/// once.
///
/// ```swift
/// switch await custody.check(account, deadline: .background) {
/// case .retired(let reason): _ = try await AccountRetirement(registry: registry).retire(account, reason: reason)
/// default: break
/// }
/// ```
package struct AccountRetirement: Sendable {
    /// The registry, opened with this process's writer role.
    private let registry: AccountRegistry

    /// Retirement through `registry`.
    package init(registry: AccountRegistry) {
        self.registry = registry
    }

    /// Moves `account` to `retired(reason)` unless it is already retired or in a stage retirement does not
    /// apply to (creating, logging out, unknown).
    package func retire(_ account: AccountKey, reason: RetirementReason) async throws(RegistryFailure) -> RetirementOutcome {
        while true {
            guard case .found(let row) = try await registry.account(account) else {
                throw .accountNotFound(account)
            }
            switch row.stage {
            case .retired(let existing):
                return .alreadyRetired(existing)
            case .creating, .loggingOut, .unknown:
                return .notApplicable(row.stage)
            case .active, .softLoggedOut:
                break
            }
            switch try await registry.transition(account, from: row.sequence, to: .retired(reason)) {
            case .applied(let retired):
                Log.identity.notice("store retired; store and key kept: \(String(describing: reason), privacy: .public)")
                return .retired(retired)
            case .lostRace:
                continue
            }
        }
    }
}

/// What a retirement did.
package enum RetirementOutcome: Sendable, Equatable {
    /// The account is now retired.
    case retired(RegisteredAccount)
    /// The account was already retired, for this reason; nothing was written.
    case alreadyRetired(RetirementReason)
    /// The account is in a stage retirement does not apply to; nothing was written.
    case notApplicable(AccountStage)
}

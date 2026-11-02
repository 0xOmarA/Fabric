package import FabricCore
package import FabricNotify

/// Which accounts a process may own (agent access 2.3, 2.4, CR-W12-59). Applied before acquisition, so an on-demand
/// episode acquires only the demanded accounts and releases one when it leaves the set, without restarting.
package enum OwnershipScope: Sendable, Hashable {
    /// Every ownable account the registry lists (the app, and an agent delivering notifications).
    case everyOwnable
    /// Only these accounts (an agent serving agent access on demand); an empty set owns nothing.
    case only(Set<AccountKey>)

    /// Whether the scope admits `account`.
    package func admits(_ account: AccountKey) -> Bool {
        switch self {
        case .everyOwnable: true
        case .only(let accounts): accounts.contains(account)
        }
    }
}

/// What a process's coordinator acquires and how the owners it builds post (agent access 2.4): the `own` arm of
/// `ServingPlan`, applied through `ProcessRuntime.apply(_:)`.
package struct OwnershipPlan: Sendable, Hashable {
    /// Every ownable account, posting as the account's preferences say: what every process did before agent access.
    package static let everyOwnable = OwnershipPlan(scope: .everyOwnable, posting: .standard)

    /// The accounts the process may own.
    package let scope: OwnershipScope
    /// How their owners post.
    package let posting: PostingProfile

    /// A plan from its parts.
    package init(scope: OwnershipScope, posting: PostingProfile) {
        self.scope = scope
        self.posting = posting
    }
}

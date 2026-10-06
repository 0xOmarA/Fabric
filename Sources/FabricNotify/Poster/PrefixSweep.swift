package import FabricCore
internal import os

/// The removal, at app launch and at agent start, of every delivered notification of an account that no process
/// may own (PN 1.8.5): no registry row, or a known stage other than `active` and `softLoggedOut` (the acquisition
/// predicate of PN 1.3.2). An account whose stage this build cannot read (an old build reading a newer registry) is
/// never swept, and neither are health notices or identifiers that name no account.
///
/// Because the swept set is exactly the set no process can own, no reconciler ever sees a swept identifier missing
/// from its delivered list, so a sweep is never recorded as a user's dismissal (R3-NOTIFICATIONS-11,
/// R3-INTEGRITY-08). The runtime maps FabricAccount's stages onto `RegistryStanding`; FabricNotify cannot see them.
///
/// ```swift
/// let standings = registry.mapValues(standing(of:))   // the runtime's mapping of AccountStage
/// let removed = await PrefixSweep(presenter: presenter).run(standings: standings)
/// ```
package struct PrefixSweep: Sendable {
    /// The presenter.
    private let presenter: any NotificationPresenter

    /// A sweep through `presenter`.
    package init(presenter: any NotificationPresenter) {
        self.presenter = presenter
    }

    /// Removes the delivered notifications of every account whose standing is `cannotBeOwned` or that `standings`
    /// does not list (no registry row); returns the identifiers removed.
    @discardableResult
    package func run(standings: [AccountKey: RegistryStanding]) async -> [NotificationIdentifier] {
        let delivered: [DeliveredNotification]
        do {
            delivered = try await presenter.delivered()
        } catch {
            Log.notifications.error("prefix sweep could not list delivered notifications; skipped until the next start")
            return []
        }
        let swept = delivered.map(\.identifier).filter { identifier in
            guard case .account(let account) = Self.owner(of: identifier) else {
                return false
            }
            switch standings[account] {
            case nil, .cannotBeOwned?: return true
            case .mayBeOwned?, .unrecognizedStage?: return false
            }
        }
        if !swept.isEmpty {
            await presenter.remove(swept)
        }
        Log.notifications.notice("prefix sweep removed \(swept.count, privacy: .public) notifications")
        return swept
    }

    /// The account whose prefix an identifier carries: `fab1.<32 hex digits>.`; health notices and identifiers of
    /// any other shape belong to no account.
    static func owner(of identifier: NotificationIdentifier) -> IdentifierOwner {
        guard !identifier.isHealthNotice else {
            return .noAccount
        }
        let fields = identifier.rawValue.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard fields.count == 3, let account = try? AccountKey(String(fields[1])) else {
            return .noAccount
        }
        return .account(account)
    }
}

/// Whether a registry row lets a process own the account (the acquisition predicate of PN 1.3.2).
package enum RegistryStanding: Sendable, Equatable {
    /// `active` or `softLoggedOut`: some process may own it, so its reconciler manages its notifications.
    case mayBeOwned
    /// A known stage under which no process may own it (`loggingOut`, `retired`, `creating`): swept.
    case cannotBeOwned
    /// A stage this build cannot read: never swept.
    case unrecognizedStage
}

/// Which account an identifier belongs to.
enum IdentifierOwner: Equatable {
    /// The account of its prefix.
    case account(AccountKey)
    /// No account (a health notice or another shape).
    case noAccount
}

package import FabricAPI
package import FabricCore
internal import FabricStore
internal import Synchronization
internal import os

/// Whether the server restricts one account, as this process last learned it from the account's requests
/// (client-server API "Account locking" and "Account suspension"; EI 1.11; CR-W0-17).
///
/// `AccountSender` reports every authenticated request of the account: a refusal with `M_USER_LOCKED` or
/// `M_USER_SUSPENDED` marks the account restricted, and the owner's work parks the refused intent
/// `accountRestricted`. The two restrictions lift differently, so they are told apart here:
///
/// - A lock refuses every authenticated request (the spec's 401 with `soft_logout: true`), and the sync engine keeps
///   polling at the maintenance profile. The first authenticated request that succeeds afterwards proves the lock
///   lifted: the watch clears it, publishes `lifted`, and wakes the owner's `RestrictionReleaseLoop`, which reopens
///   the parked work.
/// - A suspension lets `/sync` and other reads succeed throughout and refuses only some actions, so no success of
///   another request proves anything. Only the owner's probe (`RestrictionProbe`) can: when the oldest parked intent
///   goes through again, the loop calls `probeSucceeded` and the watch publishes `lifted`.
///
/// Nothing here is stored: the parked intents are the durable record, and a new process learns the restriction
/// again from its first refused request or ends it with its first probe.
///
/// ```swift
/// for await signal in context.restrictions.signals() {
///     switch signal { case .restricted(let account, let kind): ...; case .lifted(let account): ... }
/// }
/// ```
package final class AccountRestrictionWatch: Sendable {
    /// The account.
    package let account: AccountKey
    /// The restriction last learned.
    private let standing = Mutex(RestrictionStanding.unrestricted)
    /// The restricted and lifted signals, in order.
    private let changes = RuntimeBroadcast<AccountRestrictionSignal>()
    /// Advanced each time a lock is seen to lift, for the owner's release.
    let lockLifts = WakeSignal()

    /// A watch of `account`, which starts unrestricted.
    package init(account: AccountKey) {
        self.account = account
    }

    /// The restriction last learned.
    package var current: RestrictionStanding {
        standing.withLock { $0 }
    }

    /// Every later signal: `restricted` when a request is refused with a restriction other than the one already
    /// known, `lifted` when a known restriction is proven lifted.
    package func signals() -> AsyncStream<AccountRestrictionSignal> {
        changes.subscribe()
    }

    /// An authenticated request of the account was refused with `restriction`.
    package func refused(_ restriction: AccountRestriction) {
        let changed = standing.withLock { current -> Bool in
            guard current != .restricted(restriction) else {
                return false
            }
            current = .restricted(restriction)
            return true
        }
        guard changed else {
            return
        }
        Log.identity.notice("the server restricts the account: \(restriction.logName, privacy: .public)")
        changes.publish(.restricted(account, restriction))
    }

    /// An authenticated request of the account was answered: a lock, which refuses every such request, has lifted.
    /// A suspension stays, because it refuses only some actions.
    package func answered() {
        let lifted = standing.withLock { current -> Bool in
            guard case .restricted(.locked) = current else {
                return false
            }
            current = .unrestricted
            return true
        }
        guard lifted else {
            return
        }
        Log.identity.notice("the account's lock lifted")
        changes.publish(.lifted(account))
        lockLifts.notify()
    }

    /// The owner's probe went through: whatever restriction parked the account's work no longer refuses it.
    /// `released` names the intents the probe and the release reopened; a probe of work parked in an earlier process
    /// lifts a restriction this one never saw, which is signalled too.
    func probeSucceeded(released: [IntentID]) {
        let wasRestricted = standing.withLock { current -> Bool in
            defer { current = .unrestricted }
            guard case .restricted = current else {
                return false
            }
            return true
        }
        guard wasRestricted || !released.isEmpty else {
            return
        }
        Log.identity.notice("an account restriction lifted: \(released.count, privacy: .public) parked intents reopened")
        changes.publish(.lifted(account))
    }
}

/// Whether the server restricts an account, as last learned.
package enum RestrictionStanding: Sendable, Hashable {
    /// No restriction known.
    case unrestricted
    /// The server refused a request with this restriction, and nothing has proven it lifted.
    case restricted(AccountRestriction)
}

/// A change of an account's restriction, for the session state and banners (ES 1.4.5; `RestrictionBoard`).
package enum AccountRestrictionSignal: Sendable, Hashable {
    /// The server refused a request of the account with this restriction.
    case restricted(AccountKey, AccountRestriction)
    /// The restriction was proven lifted: after a lock, an authenticated request succeeded; after a suspension, the
    /// owner's probe went through. Only this clears a suspension: a `/sync` that succeeds proves nothing about it.
    case lifted(AccountKey)
}

/// How the watch names a restriction in the log.
extension AccountRestriction {
    /// The restriction's name in the log.
    fileprivate var logName: String {
        switch self {
        case .locked: "locked"
        case .suspended: "suspended"
        }
    }
}

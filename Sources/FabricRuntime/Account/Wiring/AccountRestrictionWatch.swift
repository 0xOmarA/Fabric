package import FabricAPI
package import FabricCore
internal import FabricStore
internal import Synchronization
internal import os

/// Whether the server restricts one account, as this process last learned it from the account's requests
/// (client-server API "Account locking" and "Account suspension"; EI 1.11; CR-W0-17, CR-W0-18).
///
/// `AccountSender` reports every authenticated request of the account: it takes a `RequestOrder` as the request
/// begins, then reports the refusal with `M_USER_LOCKED` or `M_USER_SUSPENDED` (the owner's work parks the refused
/// intent `accountRestricted`) or the answer. The two restrictions lift differently, so they are told apart here:
///
/// - A lock refuses every authenticated request (the spec's 401 with `soft_logout: true`), and the sync engine keeps
///   polling at the maintenance profile. The first authenticated request begun after the lock was learned that is
///   answered proves the lock lifted.
/// - A suspension lets `/sync` and other reads succeed throughout and refuses only some actions, which the spec
///   leaves to the server. The watch records the kind of every request refused (`AccountRequestKind`), and only a later
///   success of a recorded kind, begun after that kind was refused, proves the suspension lifted: the retry of a
///   parked intent (the owner's probe, or the user's Try Again) or the user doing the action again, whether or not
///   anything is still parked. A suspension whose refused actions are never tried again stays known, because nothing
///   else can prove it lifted. The owner's probe of work parked in an earlier process lifts a restriction this process
///   never saw, through `probeSucceeded`.
///
/// Either lift publishes `lifted` and advances `lifts`, which wakes the owner's `RestrictionReleaseLoop` to reopen
/// every other restricted park at once. A request begun before the restriction was learned proves nothing when it is
/// answered later, since the server may have taken it before restricting the account.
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
    /// The restriction last learned and the request count.
    private let state = Mutex(WatchState())
    /// The restricted and lifted signals, in order.
    private let changes = RuntimeBroadcast<AccountRestrictionSignal>()
    /// Advanced each time a restriction is seen to lift, for the owner's release.
    let lifts = WakeSignal()

    /// A watch of `account`, which starts unrestricted.
    package init(account: AccountKey) {
        self.account = account
    }

    /// The restriction last learned.
    package var current: RestrictionStanding {
        state.withLock { $0.learned.standing }
    }

    /// Every later signal: `restricted` when a request is refused with a restriction other than the one already
    /// known, `lifted` when a known restriction is proven lifted.
    package func signals() -> AsyncStream<AccountRestrictionSignal> {
        changes.subscribe()
    }

    /// A request of the account begins now; its answer proves a lift only if the restriction was learned before.
    package func begin() -> RequestOrder {
        state.withLock { state -> RequestOrder in
            defer { state.next = state.next.successor }
            return state.next
        }
    }

    /// An authenticated request of the account, of `kind`, was refused with `restriction`.
    package func refused(_ restriction: AccountRestriction, kind: AccountRequestKind) {
        let changed = state.withLock { state -> Bool in
            // Only a request that begins after this refusal counts as a later success of `kind`.
            let after = state.next
            switch (state.learned, restriction) {
            case (.locked, .locked):
                state.learned = .locked(since: after)
                return false
            case (.suspended(var refused), .suspended):
                refused[kind] = after
                state.learned = .suspended(refused: refused)
                return false
            case (_, .locked):
                state.learned = .locked(since: after)
                return true
            case (_, .suspended):
                state.learned = .suspended(refused: [kind: after])
                return true
            }
        }
        guard changed else {
            return
        }
        Log.identity.notice("the server restricts the account: \(restriction.logName, privacy: .public)")
        changes.publish(.restricted(account, restriction))
    }

    /// An authenticated request of the account, of `kind`, begun at `order`, was answered: a lock, which refuses every
    /// such request, has lifted when the request began after it was learned; a suspension has lifted when the request
    /// began after the server refused a request of the same kind.
    package func answered(_ kind: AccountRequestKind, began order: RequestOrder) {
        let lifted = state.withLock { state -> Bool in
            switch state.learned {
            case .unrestricted:
                return false
            case .locked(let since):
                guard order >= since else {
                    return false
                }
            case .suspended(let refused):
                guard let since = refused[kind], order >= since else {
                    return false
                }
            }
            state.lift()
            return true
        }
        guard lifted else {
            return
        }
        Log.identity.notice("an account restriction lifted: a request it refused was answered")
        publishLifted()
    }

    /// The owner's probe, begun at `order`, went through: whatever restriction parked the account's work no longer
    /// refuses it. `released` names the intents the probe and the release reopened; a probe of work parked in an
    /// earlier process lifts a restriction this one never saw, which is signalled too, unless the probe's own request
    /// already proved the lift after `order`.
    func probeSucceeded(released: [IntentID], began order: RequestOrder) {
        let lifted = state.withLock { state -> Bool in
            switch state.learned {
            case .locked, .suspended:
                state.lift()
                return true
            case .unrestricted:
                guard !released.isEmpty, !state.liftedAfter(order) else {
                    return false
                }
                state.lift()
                return true
            }
        }
        guard lifted else {
            return
        }
        Log.identity.notice("an account restriction lifted: \(released.count, privacy: .public) parked intents reopened")
        publishLifted()
    }

    /// Signals a lift to the session state and to the owner's release.
    private func publishLifted() {
        changes.publish(.lifted(account))
        lifts.notify()
    }
}

/// Where a request of the account stands among the others, numbered as each begins (CR-W0-18).
package struct RequestOrder: Sendable, Hashable, Comparable {
    /// How many requests began before this one.
    private let count: UInt64

    /// The first request's order.
    static let first = RequestOrder(count: 0)

    /// The order of the next request; it wraps only after 2^64 requests, which no process reaches.
    var successor: RequestOrder {
        RequestOrder(count: count &+ 1)
    }

    /// Orders by the count.
    package static func < (lhs: RequestOrder, rhs: RequestOrder) -> Bool {
        lhs.count < rhs.count
    }

    /// An order of `count`.
    private init(count: UInt64) {
        self.count = count
    }
}

/// The watch's state under its lock.
private struct WatchState {
    /// The restriction last learned.
    var learned = LearnedRestriction.unrestricted
    /// The order the next request takes.
    var next = RequestOrder.first
    /// When the last lift was proven.
    var lastLift = LastLift.never

    /// Records a proven lift.
    mutating func lift() {
        learned = .unrestricted
        lastLift = .before(next)
    }

    /// Whether a lift was proven after a request of `order` began.
    func liftedAfter(_ order: RequestOrder) -> Bool {
        switch lastLift {
        case .never: false
        case .before(let following): following > order
        }
    }
}

/// When the watch last proved a lift.
private enum LastLift {
    /// No lift proven in this process.
    case never
    /// Proven before the request of this order began.
    case before(RequestOrder)
}

/// A restriction as the watch learned it, with what can prove it lifted.
private enum LearnedRestriction {
    /// No restriction known.
    case unrestricted
    /// Locked: an authenticated request beginning at `since` or later that is answered proves the lift.
    case locked(since: RequestOrder)
    /// Suspended: each refused kind with the order from which a request of that kind proves the lift when answered.
    case suspended(refused: [AccountRequestKind: RequestOrder])

    /// The standing it reports.
    var standing: RestrictionStanding {
        switch self {
        case .unrestricted: .unrestricted
        case .locked: .restricted(.locked)
        case .suspended: .restricted(.suspended)
        }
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
    /// The restriction was proven lifted: after a lock, an authenticated request begun after it was answered; after a
    /// suspension, a request of a kind it refused was answered, or the owner's probe went through. Only this clears a
    /// suspension: a `/sync` or another request it never refused proves nothing about it.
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

package import FabricAPI
package import FabricCore
internal import Synchronization
internal import os

/// Whether the server holds one account to a resource limit (`M_RESOURCE_LIMIT_EXCEEDED`), as this process last learned
/// it from the account's requests: the account's `resourceLimited` health fact (PN 1.10.1; DC 6.3; DESIGN 3.20.5;
/// CR-W6-16).
///
/// `AccountSender` and `AccountTransfers` report every request of the account here, as they do to the restriction
/// watch: the order it began in, then the refusal or the answer. A refusal records the error's contact and message and
/// the kind of request refused (`AccountRequestKind`). The spec says the error "will appear on routes which attempt to
/// modify state", so a later state-changing request (an endpoint whose `EffectClass` is a write; never a `GET` or a
/// query `POST` such as `/keys/query`) that the server answers, begun after the last refusal, proves the limit lifted;
/// so does a later answer of a kind the limit refused, which is how the sync engine's own retry of a refused `/sync`
/// clears it. A read the limit never refused proves nothing.
///
/// While a refused `/sync` has not been answered again, the sync engine's maintenance retry waits on the limit
/// (`LimitRetry.syncRetrying`), which is what keeps the card from being dismissed. The fact reaches the process's
/// `HealthBoard` as the `requests` source's report through `ResourceLimitReporting`, one supervised loop of the owner
/// that publishes the latest state in order. Nothing is stored: a new process learns the limit again from the next
/// refusal.
///
/// ```swift
/// let order = limits.begin()
/// do { ... } catch .rejected(.resourceLimitExceeded(let limit), _) { limits.refused(limit, kind: kind, began: order) }
/// ```
package final class ResourceLimitWatch: Sendable {
    /// The account.
    package let account: AccountKey
    /// The limit last learned, the request count and the report last published.
    private let state = Mutex(LimitWatchState())
    /// Advanced at every change of the report.
    let changes = WakeSignal()

    /// A watch of `account`, which starts with no limit known.
    package init(account: AccountKey) {
        self.account = account
    }

    /// The account's health report from the account's requests now.
    package var current: SourceReport {
        state.withLock { $0.standing.report }
    }

    /// A request of the account begins now; its answer proves a lift only if it began after the last refusal.
    package func begin() -> RequestOrder {
        state.withLock { state -> RequestOrder in
            defer { state.next = state.next.successor }
            return state.next
        }
    }

    /// A request of the account, of `kind`, was refused with `limit`; `request` tells whether it was the sync engine's
    /// `/sync`, which the engine retries by itself.
    package func refused(_ limit: ResourceLimit, kind: AccountRequestKind, request: LimitedRequest) {
        let changed = state.withLock { state -> Bool in
            let before = state.standing.report
            let after = state.next
            var refused: [AccountRequestKind: RefusedKind] = [:]
            if case .limited(_, let earlier, _) = state.standing {
                refused = earlier
            }
            refused[kind] = RefusedKind(after: after, request: request)
            state.standing = .limited(limit, refused: refused, since: after)
            return state.standing.report != before
        }
        guard changed else {
            return
        }
        Log.sync.notice("the server refused a request of the account for a resource limit")
        changes.notify()
    }

    /// A request of the account, of `kind` and `effect`, begun at `order`, was answered.
    package func answered(_ kind: AccountRequestKind, effect: RequestEffect, began order: RequestOrder) {
        let lifted = state.withLock { state -> Bool in
            guard case .limited(_, let refused, let since) = state.standing else {
                return false
            }
            let changedState = effect == .changesState && order >= since
            let refusedKind = refused[kind].map { order >= $0.after } ?? false
            guard changedState || refusedKind else {
                return false
            }
            state.standing = .clear
            return true
        }
        guard lifted else {
            return
        }
        Log.sync.notice("a resource limit lifted: a later request of the account was answered")
        changes.notify()
    }
}

/// Whether a request the limit refused is the sync engine's `/sync`, which the engine retries by itself.
package enum LimitedRequest: Sendable, Hashable {
    /// The sync engine's long poll (`RateClass.sync`).
    case sync
    /// Any other request; nothing retries it without the user (an intent's failure stays for Try Again).
    case other
}

/// Whether a request changes the server's state, which is what a resource limit refuses (client-server API "Standard
/// error response": the error "will appear on routes which attempt to modify state"). It follows the endpoint's
/// `EffectClass`, not its HTTP method: the POSTs the spec defines as queries (`/keys/query`, `/search`, the public room
/// and user directory searches) read, so their answers prove nothing about a limit that refuses writes.
package enum RequestEffect: Sendable, Hashable {
    /// An idempotent or non-idempotent write.
    case changesState
    /// A read: every `GET` and the query `POST`s.
    case reads

    /// The effect of a request whose endpoint has `effect`.
    package init(_ effect: EffectClass) {
        switch effect {
        case .read: self = .reads
        case .idempotentWrite, .nonIdempotentWrite: self = .changesState
        }
    }
}

/// Publishes the account's `ResourceLimitWatch` to the process's `HealthBoard` as the `requests` source (CR-W6-16), one
/// supervised loop of the owner: it publishes the watch's state at the lease's start when it differs from what the board
/// was last told, then the latest state after every change, in order, so the board always ends at the watch's state.
///
/// ```swift
/// ResourceLimitReporting(watch: context.limits, board: environment.board)
/// ```
package struct ResourceLimitReporting: SupervisedLoop {
    /// `resourceLimitReporting`.
    package static let name = LoopName("resourceLimitReporting")

    /// The account's watch.
    private let watch: ResourceLimitWatch
    /// The process's health board.
    private let board: HealthBoard

    /// A loop publishing `watch` to `board`.
    package init(watch: ResourceLimitWatch, board: HealthBoard) {
        self.watch = watch
        self.board = board
    }

    /// Publishes every change until the lease ends.
    package func run(liveness: LivenessReporter) async throws(LoopExit) {
        while !Task.isCancelled {
            let generation = watch.changes.generation
            if let report = watch.unpublished() {
                await board.report(report, from: .requests, account: watch.account)
                liveness.progressed()
            }
            await watch.changes.wait(since: generation)
        }
    }
}

extension ResourceLimitWatch {
    /// The report the board has not been told yet, recorded as told; none when the board already holds it.
    fileprivate func unpublished() -> SourceReport? {
        state.withLock { state -> SourceReport? in
            let report = state.standing.report
            guard report != state.published else {
                return nil
            }
            state.published = report
            return report
        }
    }
}

/// The watch's state under its lock.
private struct LimitWatchState {
    /// The limit last learned.
    var standing = LimitStanding.clear
    /// The order the next request takes.
    var next = RequestOrder.first
    /// What the board was last told; a board never told anything holds no problem from this source.
    var published = SourceReport.clear
}

/// A resource limit as the watch learned it, with what can prove it lifted.
private enum LimitStanding {
    /// No limit known.
    case clear
    /// Limited: the latest refusal's limit, each refused kind with the order from which its answer proves the lift, and
    /// the order from which any state-changing answer proves it.
    case limited(ResourceLimit, refused: [AccountRequestKind: RefusedKind], since: RequestOrder)

    /// The health report it stands for.
    var report: SourceReport {
        switch self {
        case .clear:
            return .clear
        case .limited(let limit, let refused, _):
            let retry: LimitRetry = refused.values.contains { $0.request == .sync } ? .syncRetrying : .awaitingUser
            return .problem(.resourceLimited(limit, retry: retry))
        }
    }
}

/// One kind of request the limit refused.
private struct RefusedKind {
    /// The order from which an answer of this kind proves the lift.
    let after: RequestOrder
    /// Whether it was `/sync`.
    let request: LimitedRequest
}

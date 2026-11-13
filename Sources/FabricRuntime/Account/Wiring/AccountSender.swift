package import FabricAPI
package import FabricAccount
internal import FabricCore
package import FabricE2EE

/// The sender every component of one account uses: the process's coordinator, with each response's `Date` header
/// fed to the account's homeserver clocks (backbone 3.7: persisted deadlines are on the homeserver's clock, taken
/// from the newest `Date` seen). EI's encryption service, the verification flows, the ledger's rings and alerts,
/// FabricSearch's receive limit and the token refresher all read one clock this way, so no component needs its own
/// observation and none reads a local wall clock.
///
/// Each authenticated request's outcome also goes to the account's `AccountRestrictionWatch` (CR-W0-17, CR-W0-18),
/// with the order it began in and its `AccountRequestKind`: a refusal with `M_USER_LOCKED` or `M_USER_SUSPENDED` marks
/// the account restricted, and an answer can prove the restriction lifted, so the owner reopens the work it parked.
/// Every request of the account passes here (uploads and downloads through `AccountTransfers`, which reports the same
/// way), the sync engine's, the intent steps' and the user's retries alike, so no component reports on its own. The same
/// outcomes go to the account's `ResourceLimitWatch`: a refusal with `M_RESOURCE_LIMIT_EXCEEDED` is the account's
/// `resourceLimited` health fact until a later state-changing request, or a request of a refused kind, is answered
/// (CR-W6-16).
///
/// ```swift
/// let sender = AccountSender(base: coordinator, clock: homeserverClock, estimate: estimate, restrictions: watch, limits: limits)
/// ```
package struct AccountSender: RequestSender {
    /// The coordinator.
    private let base: any RequestSender
    /// EI's homeserver clock of the account.
    private let clock: ObservedHomeserverClock
    /// The token refresher's estimate of the same clock.
    private let estimate: ServerClockEstimate
    /// Where the account's restriction is learned.
    private let restrictions: AccountRestrictionWatch
    /// Where the account's resource limit is learned.
    private let limits: ResourceLimitWatch

    /// A sender over `base` feeding `clock` and `estimate`, reporting outcomes to `restrictions` and `limits`.
    package init(
        base: any RequestSender, clock: ObservedHomeserverClock, estimate: ServerClockEstimate, restrictions: AccountRestrictionWatch,
        limits: ResourceLimitWatch
    ) {
        self.base = base
        self.clock = clock
        self.estimate = estimate
        self.restrictions = restrictions
        self.limits = limits
    }

    /// Sends, then records the response's `Date` and the outcome.
    package func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let order = RequestOrders(restriction: restrictions.begin(), limit: limits.begin())
        let received: Received<E.Response>
        do {
            received = try await base.send(endpoint, scope: scope, options: options)
        } catch {
            answeredWithError(error)
            refused(error, endpoint, scope: scope)
            throw error
        }
        observe(received.serverDate)
        answered(endpoint, scope: scope, began: order)
        return received
    }

    /// Reads, then records the response's `Date` and the outcome.
    package func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let order = RequestOrders(restriction: restrictions.begin(), limit: limits.begin())
        let received: Received<E.Response>
        do {
            received = try await base.read(endpoint, scope: scope, options: options)
        } catch {
            answeredWithError(error)
            refused(error, endpoint, scope: scope)
            throw error
        }
        observe(received.serverDate)
        answered(endpoint, scope: scope, began: order)
        return received
    }

    /// Tells EI's clock that the server answered, when `failure` is an HTTP answer of it (a refusal, a 5xx, a rate
    /// limit, an authentication challenge, an undecodable 2xx): its `Date` does not reach the sender, so it counts as an
    /// answer without one (`ObservedHomeserverClock.observeUndated()`), which lets the Mac's clock stand in while no
    /// readable `Date` was ever seen. A server that answers only errors then no longer leaves a send waiting for its time.
    /// A failure with no answer (no path, a timeout, a cancel, a fault of this Mac) tells nothing.
    private func answeredWithError(_ failure: NetworkFailure) {
        switch failure {
        case .rejected, .serverUnavailable, .rateLimited, .interactiveAuthRequired, .protocolViolation:
            clock.observeUndated()
        case .connectivity, .outcomeUnknown, .authentication, .cancelled, .localFault:
            return
        }
    }

    /// Reports a refusal of `endpoint` with an account restriction, or of an account's request with a resource limit.
    private func refused<E: Endpoint>(_ failure: NetworkFailure, _ endpoint: E, scope: RequestScope) {
        switch failure {
        case .authentication(.accountRestricted(let restriction, let reason)):
            restrictions.refused(restriction, reason: reason, kind: AccountRequestKind(of: endpoint))
        case .rejected(.resourceLimitExceeded(let limit), _):
            guard case .account = scope else {
                return
            }
            limits.refused(limit, kind: AccountRequestKind(of: endpoint), request: E.rateClass == .sync ? .sync : .other)
        default:
            return
        }
    }

    /// Reports an answered request of the account, begun at `order`, to the limit watch, and to the restriction watch
    /// when it carried the account's access token: only such a request is refused while the account is restricted, so
    /// only its answer can prove a restriction lifted.
    private func answered<E: Endpoint>(_ endpoint: E, scope: RequestScope, began order: RequestOrders) {
        guard case .account = scope else {
            return
        }
        let kind = AccountRequestKind(of: endpoint)
        limits.answered(kind, effect: RequestEffect(E.effect), began: order.limit)
        guard case .accessToken = E.auth else {
            return
        }
        restrictions.answered(kind, began: order.restriction)
    }

    /// Feeds a known `Date` to both clocks; an answer without a readable one lets EI's clock stand in with the Mac's
    /// while the server never told its time (`ObservedHomeserverClock.observeUndated()`).
    private func observe(_ date: Knowledge<ServerInstant>) {
        if case .known(let instant) = date {
            clock.observe(instant)
        } else {
            clock.observeUndated()
        }
        estimate.observe(date)
    }
}

/// The orders one request of the account took in its two watches as it began.
struct RequestOrders: Sendable {
    /// In the restriction watch.
    let restriction: RequestOrder
    /// In the resource-limit watch.
    let limit: RequestOrder
}

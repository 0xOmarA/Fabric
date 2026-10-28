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
/// way), the sync engine's, the intent steps' and the user's retries alike, so no component reports on its own.
///
/// ```swift
/// let sender = AccountSender(base: coordinator, clock: homeserverClock, estimate: estimate, restrictions: watch)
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

    /// A sender over `base` feeding `clock` and `estimate`, reporting outcomes to `restrictions`.
    package init(base: any RequestSender, clock: ObservedHomeserverClock, estimate: ServerClockEstimate, restrictions: AccountRestrictionWatch) {
        self.base = base
        self.clock = clock
        self.estimate = estimate
        self.restrictions = restrictions
    }

    /// Sends, then records the response's `Date` and the outcome.
    package func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let order = restrictions.begin()
        let received: Received<E.Response>
        do {
            received = try await base.send(endpoint, scope: scope, options: options)
        } catch {
            refused(error, endpoint)
            throw error
        }
        observe(received.serverDate)
        answered(endpoint, scope: scope, began: order)
        return received
    }

    /// Reads, then records the response's `Date` and the outcome.
    package func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let order = restrictions.begin()
        let received: Received<E.Response>
        do {
            received = try await base.read(endpoint, scope: scope, options: options)
        } catch {
            refused(error, endpoint)
            throw error
        }
        observe(received.serverDate)
        answered(endpoint, scope: scope, began: order)
        return received
    }

    /// Reports a refusal of `endpoint` with an account restriction.
    private func refused<E: Endpoint>(_ failure: NetworkFailure, _ endpoint: E) {
        if case .authentication(.accountRestricted(let restriction)) = failure {
            restrictions.refused(restriction, kind: AccountRequestKind(of: endpoint))
        }
    }

    /// Reports an answered request, begun at `order`, that carried the account's access token: only such a request is
    /// refused while the account is restricted, so only its answer can prove a restriction lifted.
    private func answered<E: Endpoint>(_ endpoint: E, scope: RequestScope, began order: RequestOrder) {
        guard case .account = scope, case .accessToken = E.auth else {
            return
        }
        restrictions.answered(AccountRequestKind(of: endpoint), began: order)
    }

    /// Feeds a known `Date` to both clocks.
    private func observe(_ date: Knowledge<ServerInstant>) {
        if case .known(let instant) = date {
            clock.observe(instant)
        }
        estimate.observe(date)
    }
}

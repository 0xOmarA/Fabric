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
/// ```swift
/// let sender = AccountSender(base: coordinator, clock: homeserverClock, estimate: estimate)
/// ```
package struct AccountSender: RequestSender {
    /// The coordinator.
    private let base: any RequestSender
    /// EI's homeserver clock of the account.
    private let clock: ObservedHomeserverClock
    /// The token refresher's estimate of the same clock.
    private let estimate: ServerClockEstimate

    /// A sender over `base` feeding `clock` and `estimate`.
    package init(base: any RequestSender, clock: ObservedHomeserverClock, estimate: ServerClockEstimate) {
        self.base = base
        self.clock = clock
        self.estimate = estimate
    }

    /// Sends, then records the response's `Date`.
    package func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let received = try await base.send(endpoint, scope: scope, options: options)
        observe(received.serverDate)
        return received
    }

    /// Reads, then records the response's `Date`.
    package func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let received = try await base.read(endpoint, scope: scope, options: options)
        observe(received.serverDate)
        return received
    }

    /// Feeds a known `Date` to both clocks.
    private func observe(_ date: Knowledge<ServerInstant>) {
        if case .known(let instant) = date {
            clock.observe(instant)
        }
        estimate.observe(date)
    }
}

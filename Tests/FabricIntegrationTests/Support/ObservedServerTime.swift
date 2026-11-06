import FabricAPI
import FabricCore
import FabricE2EE
import FabricTestDoubles
import FabricTestTime

/// A sender that forwards every request to `base` and feeds each answer's `Date` into one homeserver clock, the shape
/// of the account runtime's `AccountSender` (backbone 3.7: persisted deadlines are on the homeserver's clock, taken from
/// the newest `Date` seen). An owner of the integration tests sends its kinds and its sync engine through it and hands
/// `clock` to the components that read the homeserver's time, so that time follows tuwunel's `Date` headers and the
/// fixture's manual clock, never this Mac's wall clock (docs/TESTING.md 2).
///
/// The clock knows nothing until the first answer arrived: a test that encrypts before any request was answered runs
/// one sync first (`AdminOwner.awaitJoin` does).
///
/// ```swift
/// let sender = ServerDateSender(base: setup.sender, time: fixture.net.clocks)
/// let context = EncryptionContext(device: own, facts: facts, policy: policy, homeserverClock: sender.clock, time: fixture.net.clocks.timeSource)
/// ```
struct ServerDateSender: RequestSender {
    /// The sender that answers.
    private let base: any RequestSender
    /// The homeserver clock every answer's `Date` feeds.
    let clock: ObservedHomeserverClock

    /// A sender over `base` whose clock measures elapsed time on `time`'s continuous clock, which only the test moves.
    init(base: any RequestSender, time: TestTimeSource) {
        self.base = base
        clock = ObservedHomeserverClock(continuous: time.continuous)
    }

    /// Sends, then records the answer's `Date`.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let received = try await base.send(endpoint, scope: scope, options: options)
        observe(received.serverDate)
        return received
    }

    /// Reads, then records the answer's `Date`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let received = try await base.read(endpoint, scope: scope, options: options)
        observe(received.serverDate)
        return received
    }

    /// Feeds a known `Date` to the clock; an answer without one tells it nothing.
    private func observe(_ date: Knowledge<ServerInstant>) {
        if case .known(let instant) = date {
            clock.observe(instant)
        }
    }
}

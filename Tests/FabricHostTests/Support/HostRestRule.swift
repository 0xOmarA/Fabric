import FabricCore
import FabricJSON
import FabricTestDoubles
import Synchronization
import Testing

/// The rest rule of a host composed in the test process (CR-W13-168). A host counts as settled while its requests are
/// on the wire (`net.exchange` is one of `HostQuiescence.outsideWaits`), so at every rest the host's harness wraps (a
/// settle or advance through `ComposedHost.quiescence`, a `settle` or `advanceClock` line through `RunningHost`,
/// `StartedMember` or a world's own `send`, the settle after a quit) the exchanges its coordinator has on the wire
/// (`net.inFlight`) must be exactly the requests its `MemoryTransport` handed to the homeserver that the server has not
/// answered back (`heldByServers`). The wire hands a request to the server on the task that sends it and the server
/// answers on the task that acts, so nothing is in transit at rest: a difference is a request FabricNet started that
/// never reached the server (a hand-off the host's activity does not track) or an answer that never reached FabricNet.
/// A test that answers the server from another thread (`HostSettleTests`' deliveries) tests the settle primitive with
/// its own `HostQuiescence`, outside the rule.
///
/// ```swift
/// let rule = HostRestRule(onTheWire: environment.exchanges, wire: transport, reporting: .issue)
/// try rule.check()                                         // throws ComposedHostFailure.exchangesUnmatched
/// rule.enforce(after: "settle", answered: answer, sourceLocation: #_sourceLocation)   // records an issue
/// ```
struct HostRestRule: Sendable {
    /// The lines that settle the host, after whose `ok` answer the host is at rest.
    static let settlingLines: Set<String> = ["settle", "advanceClock"]

    /// The coordinator's exchanges on the wire (`net.inFlight` of the host's census).
    private let onTheWire: LiveCounter
    /// The host's in-process wire to the homeserver.
    private let wire: MemoryTransport
    /// Where a breach found after a line or a quit goes.
    private let reporting: RestBreachReporting

    /// The rule over `onTheWire` and `wire`, reporting the breaches `enforce` finds as `reporting` says.
    init(onTheWire: LiveCounter, wire: MemoryTransport, reporting: RestBreachReporting) {
        self.onTheWire = onTheWire
        self.wire = wire
        self.reporting = reporting
    }

    /// Both counts now.
    var reading: HostExchanges {
        HostExchanges(onTheWire: onTheWire.current, heldByServer: wire.heldByServers)
    }

    /// Throws `ComposedHostFailure.exchangesUnmatched` with both counts when they differ now; call it once the host is
    /// at rest.
    func check() throws(ComposedHostFailure) {
        let reading = reading
        guard reading.isMatched else {
            throw .exchangesUnmatched(reading)
        }
    }

    /// The rule after the line `command` answered `answer`: a settling line that answered `ok` left the host at rest, so
    /// its counts must match; any other line, or a refused one, is no rest and is not read.
    func enforce(after command: String, answered answer: JSONValue, sourceLocation: SourceLocation) {
        guard Self.settlingLines.contains(command), answer[member: "ok"] == true else {
            return
        }
        enforce(at: "the \(command) line", sourceLocation: sourceLocation)
    }

    /// The rule at `moment`, a rest the harness reached: a breach records an issue at `sourceLocation`, or goes to the
    /// log the tests of the rule read.
    func enforce(at moment: String, sourceLocation: SourceLocation) {
        let reading = reading
        guard !reading.isMatched else {
            return
        }
        switch reporting {
        case .issue:
            Issue.record(
                Comment(rawValue: "the host came to rest after \(moment) with \(reading): a request between FabricNet and the server, or an answer between the server and FabricNet, that no tracked task waits for (CR-W13-168)"),
                sourceLocation: sourceLocation)
        case .kept(let breaches):
            breaches.record(RestBreach(moment: moment, exchanges: reading))
        }
    }
}

/// A composed host's exchanges at a moment: what its coordinator has on the wire and how many of its requests the
/// homeserver holds unanswered. At a rest both are equal (`HostRestRule`).
struct HostExchanges: Sendable, Equatable, CustomStringConvertible {
    /// The exchanges its coordinator has on the wire (`net.inFlight`).
    let onTheWire: Int
    /// Its requests the server received and has not answered back (`MemoryTransport.heldByServers`).
    let heldByServer: Int

    /// Whether every exchange on the wire is a request the server holds, and the other way round.
    var isMatched: Bool {
        onTheWire == heldByServer
    }

    /// `2 on the wire, 1 held by the server`, for a failure's message.
    var description: String {
        "\(onTheWire) on the wire, \(heldByServer) held by the server"
    }
}

/// Where the rest-rule breaches a composed host's lines and quit find go.
enum RestBreachReporting: Sendable {
    /// Each records an issue at the caller, so a test whose host breaks the rule fails there.
    case issue
    /// Each is kept in the log, for the tests of the rule itself, which must not record a known issue (one would end a
    /// `--repeat-until fail` run after its first repetition).
    case kept(RestBreaches)
}

/// One breach of the rest rule: the rest at which it was found and both counts then.
struct RestBreach: Sendable, Equatable {
    /// The rest: `the settle line`, `the advanceClock line`, `the runtime's quit` (`RunningHost.quit()`), `the settle
    /// after the quit` (`ComposedHost.settleAfterQuit`), `the member's quit` (`StartedMember.settleAfterQuit`).
    let moment: String
    /// Both counts at that rest.
    let exchanges: HostExchanges
}

/// The breaches a composed host found, oldest first, for the tests of the rule (`RestBreachReporting.kept`).
final class RestBreaches: Sendable {
    /// The breaches.
    private let state = Mutex<[RestBreach]>([])

    /// None yet.
    init() {}

    /// Keeps `breach`.
    func record(_ breach: RestBreach) {
        state.withLock { $0.append(breach) }
    }

    /// The breaches so far, oldest first.
    var recorded: [RestBreach] {
        state.withLock { $0 }
    }
}

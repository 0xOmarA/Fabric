package import FabricJSON

/// One host process a `Timeline` drives (docs/TESTING.md 2 "Processes"; PN 4.4): a `FabricHost` on `--clock manual
/// --signals relay`, reached over its control lines (`ManualHostChannel`), or a stand-in a harness self-test scripts.
///
/// The timeline only asks what the host's control lines answer: `settle` and `advanceClock` with the reading each answer
/// carries, the `signal` events the host posted, and the `signal` line that delivers another host's post. A host whose
/// process ended says so (`hasEnded`), and the timeline leaves it out from then on.
package protocol TimelineHost: Sendable {
    /// The host's name in failures.
    var name: String { get }
    /// The data root the host runs on: the timeline carries a signal only between hosts of one root, as the platform
    /// channel scopes every post to its root.
    var signalScope: String { get }
    /// Whether the host's process has ended (it quit, was killed or reached a crash point).
    var hasEnded: Bool { get }

    /// Answers once the host is settled after an outside stimulus (`settle`), with its reading then.
    func settle() async throws(HarnessFailure) -> HostClockReading

    /// Moves the host's manual clocks by `duration` (`asleep`: the continuous clock only, a sleeping Mac) and answers once
    /// the host is settled again, with its reading then (`advanceClock`).
    func advanceClock(by duration: Duration, asleep: Bool) async throws(HarnessFailure) -> HostClockReading

    /// Moves the host's clocks deadline by deadline towards `duration` while nothing else moves, stopping after the
    /// first wake that changed its exchanges on the wire or posted a signal (`advanceClock` with `untilOutside`); answers
    /// how far the clocks moved (whole milliseconds) and the reading then.
    func advanceAlone(by duration: Duration, asleep: Bool) async throws(HarnessFailure) -> HostAdvance

    /// Every signal the host posted so far, oldest first (its `signal` events); the timeline relays those past the
    /// ones it already carried.
    func postedSignals() -> [RelayedSignal]

    /// Delivers a signal another host of the root posted (`signal`).
    func deliver(_ signal: RelayedSignal) async throws(HarnessFailure)
}

/// The proxy listener one host's requests go through, as a `Timeline` reads and moves it: a `FaultProxy` on the
/// virtual clock with virtual long polls, or a stand-in a harness self-test scripts.
package protocol TimelineListener: Sendable {
    /// Answers once every request the listener has open is parked on what only the test ends (`await_parked`), with
    /// its reading then.
    func parkedReading() async throws(HarnessFailure) -> ListenerReading

    /// The listener's reading now, without waiting (`pending`).
    func currentReading() async throws(HarnessFailure) -> ListenerReading

    /// Notes that the test may have written at the server outside every listener (`note_write`): each long poll the
    /// listener holds parked asks the server again before it counts as parked.
    func noteWrite() async throws(HarnessFailure)

    /// Moves the listener's virtual clock by `duration`, waking every sleeper whose time came.
    func advanceClock(by duration: Duration) async throws(HarnessFailure)

    /// Parks every request arriving or in flight before it is forwarded or answered, until `thaw()`: while its host
    /// advances alone, a request the host starts waits at the listener until every clock reached the host's instant.
    func freeze() async throws(HarnessFailure)

    /// Lets the parked requests of a freeze go on.
    func thaw() async throws(HarnessFailure)
}

/// How far a host advanced alone (`TimelineHost.advanceAlone`), and its reading then.
package struct HostAdvance: Sendable, Equatable {
    /// How far its clocks moved, in whole milliseconds.
    package let advanced: Duration
    /// Its reading once it settled there.
    package let reading: HostClockReading

    /// An advance of `advanced` ending at `reading`.
    package init(advanced: Duration, reading: HostClockReading) {
        self.advanced = advanced
        self.reading = reading
    }
}

/// What a manual host's `settle` and `advanceClock` answers say (PN 4.4): its clocks, its next deadline and the
/// exchanges its coordinator has on the wire.
package struct HostClockReading: Sendable, Equatable {
    /// The continuous clock's offset from the host's start.
    package let continuous: Duration
    /// The suspending clock's offset from the host's start.
    package let suspending: Duration
    /// The host's first sleeper, `nil` when nothing sleeps.
    package let nextDeadline: HostDeadline?
    /// The exchanges the host's coordinator has on the wire.
    package let exchangesInFlight: Int

    /// A reading from its parts: a stand-in host's, or one decoded from an answer.
    package init(continuous: Duration, suspending: Duration, nextDeadline: HostDeadline?, exchangesInFlight: Int) {
        self.continuous = continuous
        self.suspending = suspending
        self.nextDeadline = nextDeadline
        self.exchangesInFlight = exchangesInFlight
    }

    /// The reading of a `settle`, `advanceClock` or `clock` answer of `host`: `{"continuous": ms, "suspending": ms,
    /// "nextDeadline": ms or null, "nextDeadlineClock": "continuous" or "suspending", "exchangesInFlight": n, ...}`.
    package init(answer: JSONView, of host: String) throws(HarnessFailure) {
        let what = "\(host)'s clock reading"
        let deadline: HostDeadline?
        if let next = answer["nextDeadline"], !next.isNull {
            let clockName = try Self.decoded(what) { () throws(JSONDecodingError) in try answer.decode(String.self, at: "nextDeadlineClock") }
            let clock: HostClockKind
            switch clockName {
            case "continuous": clock = .continuous
            case "suspending": clock = .suspending
            default: throw .malformed(what: what, reason: "nextDeadlineClock \(clockName) names no clock")
            }
            deadline = HostDeadline(
                after: .milliseconds(try Self.decoded(what) { () throws(JSONDecodingError) in try next.decode(Int64.self) }), clock: clock)
        } else {
            deadline = nil
        }
        self.init(
            continuous: .milliseconds(try Self.decoded(what) { () throws(JSONDecodingError) in try answer.decode(Int64.self, at: "continuous") }),
            suspending: .milliseconds(try Self.decoded(what) { () throws(JSONDecodingError) in try answer.decode(Int64.self, at: "suspending") }),
            nextDeadline: deadline,
            exchangesInFlight: try Self.decoded(what) { () throws(JSONDecodingError) in try answer.decode(Int.self, at: "exchangesInFlight") })
    }

    /// Runs a decoding step of the reading named `what`, a decoding error becoming the harness's malformed answer.
    private static func decoded<Value>(_ what: String, _ body: () throws(JSONDecodingError) -> Value) throws(HarnessFailure) -> Value {
        do {
            return try body()
        } catch {
            throw .malformed(what: what, reason: "\(error)")
        }
    }
}

/// A host's first sleeper: the awake advance that wakes it (whole milliseconds, rounded up) and the clock it sleeps on.
package struct HostDeadline: Sendable, Equatable {
    /// The awake advance that wakes the sleeper.
    package let after: Duration
    /// The clock the sleeper waits on; only a continuous sleeper wakes while the machine sleeps.
    package let clock: HostClockKind

    /// A deadline `after` from now on `clock`.
    package init(after: Duration, clock: HostClockKind) {
        self.after = after
        self.clock = clock
    }
}

/// The two manual clocks of a host.
package enum HostClockKind: Sendable, Equatable {
    /// Moves while awake and while the machine sleeps.
    case continuous
    /// Moves only while awake.
    case suspending
}

/// What a listener's `pending` and `await_parked` answers say that a `Timeline` compares: how many requests are open,
/// how many of them are parked, how many of them their client gave up, how many it received since it opened, and its
/// first sleeper.
package struct ListenerReading: Sendable, Equatable {
    /// Requests received and not yet fully written back.
    package let open: Int
    /// Open requests parked on what only the test ends (the virtual clock, a hold, a black hole, a freeze).
    package let parked: Int
    /// Open requests whose client closed its connection: a host that cancelled a parked long poll (a yield does) no
    /// longer counts it, while the listener holds it until its own timer ends it.
    package let abandoned: Int
    /// Requests received so far (the log's next index): a request that arrived and finished between two readings
    /// leaves `open` as it was but moves this.
    package let received: Int
    /// How far the listener's first sleeper is from now, `nil` when nothing sleeps.
    package let nextDeadline: Duration?

    /// A reading from its parts.
    package init(open: Int, parked: Int, abandoned: Int, received: Int, nextDeadline: Duration?) {
        self.open = open
        self.parked = parked
        self.abandoned = abandoned
        self.received = received
        self.nextDeadline = nextDeadline
    }

    /// The reading of a listener's pending state.
    package init(_ pending: ProxyPending) {
        self.init(
            open: pending.inFlight, parked: pending.parked, abandoned: pending.abandoned, received: pending.received,
            nextDeadline: pending.nextDeadline)
    }

    /// The open requests a client still has in flight: what a settled host's exchanges on the wire must equal.
    package var connected: Int {
        open - abandoned
    }
}

/// One signal a host posted, as its `signal` event names it and another host's `signal` line takes it.
package struct RelayedSignal: Sendable, Equatable {
    /// The signal's code (`storeCommitted`, `yieldRequested`, ...).
    package let code: String
    /// The account it names; `nil` for a signal about the whole root.
    package let account: String?

    /// A signal from its code and account.
    package init(code: String, account: String?) {
        self.code = code
        self.account = account
    }
}

/// The proxy listener is the timeline's view of the server: it parks a long poll on its virtual clock, and the
/// timeline steps that clock with the hosts'.
extension FaultProxy: TimelineListener {
    /// The reading once every open request is parked (`awaitParked(.everyOpenRequest)`).
    package func parkedReading() async throws(HarnessFailure) -> ListenerReading {
        ListenerReading(try await awaitParked(.everyOpenRequest))
    }

    /// The reading now (`pending()`).
    package func currentReading() async throws(HarnessFailure) -> ListenerReading {
        ListenerReading(try await pending())
    }
}

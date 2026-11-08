import FabricTestHarness
import Synchronization

/// The order in which a `Timeline` asked its scripted participants for something, one line per call
/// (`alice.settle`, `alice-listener.advance(30000)`), so a self-test reads the timeline's order of moves.
final class TimelineCallLog: Sendable {
    /// The lines so far.
    private let lines = Mutex<[String]>([])

    /// Records one call.
    func record(_ line: String) {
        lines.withLock { $0.append(line) }
    }

    /// Every call so far, oldest first.
    var calls: [String] {
        lines.withLock { $0 }
    }

    /// The calls whose line starts with `prefix`.
    func calls(startingWith prefix: String) -> [String] {
        calls.filter { $0.hasPrefix(prefix) }
    }
}

/// A host of a `Timeline` self-test: a manual clock with sleepers at fixed instants, and exchange counts a script gives
/// one per `settle` (the last one repeating), so a test plays an answer that the host consumes only at its second
/// settle, or a request it sent that its listener sees only later. Nothing runs and no time passes.
final class ScriptedHost: TimelineHost {
    /// The host's name in the log.
    let name: String
    /// The root it runs on.
    let signalScope: String
    /// Where its calls are recorded.
    private let log: TimelineCallLog
    /// Its clock, script and signals.
    private let state: Mutex<ScriptedHostState>

    /// A host named `name` on `scope` whose clock wakes sleepers at `deadlines` (on `sleepsOn`), whose settles report
    /// `exchanges` in turn, which has posted `posted` already and whose wakes at `outside` start an exchange, so an
    /// advance alone stops there.
    init(
        _ name: String, scope: String = "root", log: TimelineCallLog, exchanges: [Int] = [0], deadlines: [Duration] = [],
        sleepsOn: HostClockKind = HostClockKind.continuous, posted: [RelayedSignal] = [], outside: [Duration] = []
    ) {
        self.name = name
        signalScope = scope
        self.log = log
        state = Mutex(ScriptedHostState(exchanges: exchanges, deadlines: deadlines, clock: sleepsOn, posted: posted, outside: outside))
    }

    /// Whether the test ended the host.
    var hasEnded: Bool {
        state.withLock { $0.ended }
    }

    /// Ends the host: its next line fails.
    func end() {
        state.withLock { $0.ended = true }
    }

    /// Adds a signal the host posted.
    func post(_ signal: RelayedSignal) {
        state.withLock { $0.posted.append(signal) }
    }

    /// How many settles it answered.
    var settles: Int {
        state.withLock { $0.settles }
    }

    /// The signals delivered to it, oldest first.
    var delivered: [RelayedSignal] {
        state.withLock { $0.delivered }
    }

    /// Answers with the next scripted exchange count.
    func settle() async throws(HarnessFailure) -> HostClockReading {
        log.record("\(name).settle")
        return try state.withLock { state throws(HarnessFailure) in
            guard !state.ended else {
                throw .peerClosed(name: name)
            }
            let exchanges = state.exchanges.count > 1 ? state.exchanges.removeFirst() : state.exchanges.first ?? 0
            state.settles += 1
            state.current = exchanges
            return state.reading
        }
    }

    /// Moves the clock, dropping the sleepers it passes.
    func advanceClock(by duration: Duration, asleep: Bool) async throws(HarnessFailure) -> HostClockReading {
        log.record("\(name).advance(\(Self.milliseconds(duration))\(asleep ? ", asleep" : ""))")
        return try state.withLock { state throws(HarnessFailure) in
            guard !state.ended else {
                throw .peerClosed(name: name)
            }
            state.now += duration
            let now = state.now
            state.deadlines.removeAll { $0 <= now }
            return state.reading
        }
    }

    /// Moves the clock towards `duration`, stopping at the first wake that starts an exchange (`outside`).
    func advanceAlone(by duration: Duration, asleep: Bool) async throws(HarnessFailure) -> HostAdvance {
        log.record("\(name).alone(\(Self.milliseconds(duration)))")
        return try state.withLock { state throws(HarnessFailure) in
            guard !state.ended else {
                throw .peerClosed(name: name)
            }
            let start = state.now
            let stop = state.outside.filter { $0 > start && $0 <= start + duration }.min() ?? start + duration
            state.now = stop
            state.deadlines.removeAll { $0 <= stop }
            state.outside.removeAll { $0 <= stop }
            return HostAdvance(advanced: stop - start, reading: state.reading)
        }
    }

    /// The whole milliseconds of `duration`, for the log.
    static func milliseconds(_ duration: Duration) -> Int64 {
        duration.components.seconds * 1_000 + duration.components.attoseconds / 1_000_000_000_000_000
    }

    /// The signals posted so far.
    func postedSignals() -> [RelayedSignal] {
        state.withLock { $0.posted }
    }

    /// Records the delivery.
    func deliver(_ signal: RelayedSignal) async throws(HarnessFailure) {
        log.record("\(name).deliver(\(signal.code))")
        try state.withLock { state throws(HarnessFailure) in
            guard !state.ended else {
                throw .peerClosed(name: name)
            }
            state.delivered.append(signal)
        }
    }
}

/// What a `ScriptedHost` holds.
private struct ScriptedHostState {
    /// The exchange counts of the coming settles; the last one repeats.
    var exchanges: [Int]
    /// The instants its sleepers wake at, on its clock.
    var deadlines: [Duration]
    /// The clock its sleepers wait on.
    let clock: HostClockKind
    /// The signals it posted.
    var posted: [RelayedSignal]
    /// The instants at which a wake starts an exchange.
    var outside: [Duration]
    /// Its clock.
    var now = Duration.zero
    /// Its exchange count at the last settle.
    var current = 0
    /// How many settles it answered.
    var settles = 0
    /// The signals delivered to it.
    var delivered: [RelayedSignal] = []
    /// Whether the test ended it.
    var ended = false

    /// Its reading now.
    var reading: HostClockReading {
        let next = deadlines.filter { $0 > now }.min().map { HostDeadline(after: $0 - now, clock: clock) }
        return HostClockReading(continuous: now, suspending: now, nextDeadline: next, exchangesInFlight: current)
    }
}

/// A listener of a `Timeline` self-test: a virtual clock with sleepers at fixed instants, and readings a script gives one
/// per `await_parked` and one per `pending` (the last one repeating).
///
/// It answers at most `maximumParkedReads` `await_parked` calls and fails the next: a timeline that kept settling against
/// a script that does not change would otherwise never return, and a self-test should fail instead.
final class ScriptedListener: TimelineListener {
    /// The most `await_parked` calls a scripted listener answers; no self-test's settles take more rounds.
    static let maximumParkedReads = 100

    /// The listener's name in the log.
    let name: String
    /// Where its calls are recorded.
    private let log: TimelineCallLog
    /// Its clock and scripts.
    private let state: Mutex<ScriptedListenerState>

    /// A listener named `name` whose `await_parked` answers report `parked` in turn and whose `pending` answers report
    /// `current` in turn (each a count of open, all parked, and the received count), with sleepers at `deadlines`.
    init(_ name: String, log: TimelineCallLog, parked: [ScriptedCounts] = [ScriptedCounts()], current: [ScriptedCounts]? = nil, deadlines: [Duration] = []) {
        self.name = name
        self.log = log
        state = Mutex(ScriptedListenerState(parked: parked, current: current ?? parked, deadlines: deadlines))
    }

    /// How many `await_parked` calls it answered.
    var parkedCalls: Int {
        state.withLock { $0.parkedCalls }
    }

    /// Answers the next scripted parked reading.
    func parkedReading() async throws(HarnessFailure) -> ListenerReading {
        log.record("\(name).parked")
        return try state.withLock { state throws(HarnessFailure) in
            guard state.parkedCalls < Self.maximumParkedReads else {
                throw .malformed(what: "\(name)'s await_parked", reason: "asked more than \(Self.maximumParkedReads) times: the settle never ends")
            }
            state.parkedCalls += 1
            let counts = state.parked.count > 1 ? state.parked.removeFirst() : state.parked.first ?? ScriptedCounts()
            return state.reading(counts)
        }
    }

    /// Answers the next scripted current reading.
    func currentReading() async throws(HarnessFailure) -> ListenerReading {
        log.record("\(name).pending")
        return state.withLock { state in
            let counts = state.current.count > 1 ? state.current.removeFirst() : state.current.first ?? ScriptedCounts()
            return state.reading(counts)
        }
    }

    /// Records the noted write.
    func noteWrite() async throws(HarnessFailure) {
        log.record("\(name).note")
    }

    /// Records the freeze.
    func freeze() async throws(HarnessFailure) {
        log.record("\(name).freeze")
    }

    /// Records the thaw.
    func thaw() async throws(HarnessFailure) {
        log.record("\(name).thaw")
    }

    /// Moves the clock, dropping the sleepers it passes.
    func advanceClock(by duration: Duration) async throws(HarnessFailure) {
        log.record("\(name).advance(\(ScriptedHost.milliseconds(duration)))")
        state.withLock { state in
            state.now += duration
            let now = state.now
            state.deadlines.removeAll { $0 <= now }
        }
    }
}

/// One scripted reading of a listener: `open` requests, all parked, `abandoned` of them by their clients, `received` so
/// far.
struct ScriptedCounts: Sendable {
    /// Open requests, every one parked.
    var open = 0
    /// Open requests whose client closed its connection.
    var abandoned = 0
    /// Requests received so far.
    var received = 0
}

/// What a `ScriptedListener` holds.
private struct ScriptedListenerState {
    /// The readings of the coming `await_parked` calls.
    var parked: [ScriptedCounts]
    /// The readings of the coming `pending` calls.
    var current: [ScriptedCounts]
    /// The instants its sleepers wake at.
    var deadlines: [Duration]
    /// Its clock.
    var now = Duration.zero
    /// How many `await_parked` calls it answered.
    var parkedCalls = 0

    /// The reading of `counts` now.
    func reading(_ counts: ScriptedCounts) -> ListenerReading {
        ListenerReading(
            open: counts.open, parked: counts.open, abandoned: counts.abandoned, received: counts.received, nextDeadline: deadlines.filter { $0 > now }.min().map { $0 - now })
    }
}

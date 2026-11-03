internal import FabricCore
internal import FabricJSON
internal import FabricNet
internal import FabricTestTime

/// How a manual host tells a test that it has done everything a stimulus set in motion (backbone 3.7; PN 4.4 `settle`
/// and `advanceClock`).
///
/// A host is settled when every tracked task has reached a tracked wait or finished and every external wait it is
/// parked at is a request on the wire (`Activity.quiescent(waitingOnlyOn:)` with the coordinator's exchange source): a
/// host settles while a server holds its request, which only the server's answer ends, and not while a local external
/// wait runs (a Keychain lane, a child process), whose answer would come on its own and make the host busy after it
/// had answered. `settle` with a number of exchanges also waits until the coordinator has exactly that many on the
/// wire, so a response the server delivered in between is consumed (the exchange leaves the table before its caller
/// resumes, and the caller's work makes the host busy until it parks again) before the test moves any clock. It loops:
///
/// ```
/// settled; exchanges == n → answer
///          exchanges > n  → wait until at most n are on the wire, then again
///          exchanges < n  → refuse: nothing that runs can start another without a stimulus
/// ```
///
/// Every wait is event-driven: quiescence is resumed by the task whose park makes it, the exchange count by the
/// completion that lowers it. Called from an untracked task (a control line).
struct HostQuiescence: Sendable {
    /// The host's manual clocks and the activity their tasks are counted in.
    let time: ManualTimeSource
    /// The coordinator's exchanges on the wire.
    let exchanges: any ExchangeCount

    /// Returns once the host is quiescent, and when `target` is given, has exactly `target` exchanges on the wire.
    func settle(untilExchanges target: Int?) async throws(ControlFailure) {
        while true {
            try await settled()
            let count = exchanges.current
            guard let target, count != target else {
                return
            }
            guard count > target else {
                throw .hostFailure("settle: the host is quiescent with \(count) exchanges in flight, fewer than \(target)")
            }
            guard case .reached = await exchanges.untilLive(atMost: target) else {
                throw .hostFailure("settle was cancelled")
            }
        }
    }

    /// Moves the clocks by `duration` (`asleep`: the continuous clock only), waking each due sleeper in turn, and returns
    /// once the host is settled.
    func advance(by duration: Duration, asleep: Bool) async throws(ControlFailure) {
        if asleep {
            await time.sleepMachine(for: duration)
        } else {
            await time.advance(by: duration)
        }
        try await settled()
    }

    /// Returns once no tracked task is busy and every external wait is a request on the wire.
    private func settled() async throws(ControlFailure) {
        guard case .reached = await time.activity.quiescent(waitingOnlyOn: [RequestCoordinator.exchangeWaitSource]) else {
            throw .hostFailure("settle was cancelled")
        }
    }

    /// The clocks, the next deadline, the busy tasks and the exchanges on the wire, read now: `{"continuous": ms,
    /// "suspending": ms, "nextDeadline": ms or null, "nextDeadlineClock": "continuous" or "suspending" (absent with no
    /// deadline), "sleepers": n, "running": [labels], "exchangesInFlight": n}`. `nextDeadline` is the awake advance, in
    /// whole milliseconds rounded up, that wakes the first sleeper.
    var reading: JSONValue {
        var members: [JSONObject.Member] = [
            JSONObject.Member(key: "continuous", value: .number(JSONNumber(HostDurations.milliseconds(of: time.continuous.now.offset)))),
            JSONObject.Member(key: "suspending", value: .number(JSONNumber(HostDurations.milliseconds(of: time.suspending.now.offset)))),
        ]
        if let next = time.nextDeadline {
            members.append(JSONObject.Member(key: "nextDeadline", value: .number(JSONNumber(HostDurations.millisecondsReaching(next.after)))))
            members.append(JSONObject.Member(key: "nextDeadlineClock", value: .string(Self.name(of: next.clock))))
        } else {
            members.append(JSONObject.Member(key: "nextDeadline", value: .null))
        }
        members.append(JSONObject.Member(key: "sleepers", value: .number(JSONNumber(Int64(time.sleeperCount)))))
        let running = time.activity.snapshot?.running ?? []
        members.append(JSONObject.Member(key: "running", value: .array(running.map { .string($0) })))
        members.append(JSONObject.Member(key: "exchangesInFlight", value: .number(JSONNumber(Int64(exchanges.current)))))
        return .object(JSONObject(members: members))
    }

    /// The name of a clock in answers.
    private static func name(of clock: ManualClockKind) -> String {
        switch clock {
        case .continuous: "continuous"
        case .suspending: "suspending"
        }
    }
}

/// The exchanges a coordinator has on the wire, as `settle` reads and awaits them: the census's `net.inFlight`
/// counter, which the coordinator's in-flight table keeps equal to its size.
protocol ExchangeCount: Sendable {
    /// The exchanges on the wire now.
    var current: Int { get }
    /// Returns `.reached` once at most `limit` are on the wire, resumed by the completion that makes it, or `.cancelled`
    /// when the calling task is cancelled first.
    func untilLive(atMost limit: Int) async -> ActivityWaitEnd
}

/// The census counter `net.inFlight` is the host's exchange count: its count is the in-flight table's size and its
/// wait is resumed by the completion that lowers it.
extension LiveCounter: ExchangeCount {}

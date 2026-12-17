internal import FabricCore
internal import FabricJSON
internal import FabricNet
internal import FabricRuntime
internal import FabricStore
internal import FabricTestTime

/// How a manual host tells a test that it has done everything a stimulus set in motion (backbone 3.7; PN 4.4 `settle`
/// and `advanceClock`).
///
/// A host is settled when every tracked task has reached a tracked wait or finished and every external wait it is
/// parked at is one only something outside the process ends (`Activity.quiescent(waitingOnlyOn:)` with
/// `outsideWaits`): a request on the wire, which only the server's answer ends, a standby on `app.lock` or a lease
/// acquisition blocked on another holder's `owner.lock`, which only that process ends by letting go. It does not
/// settle while a local external wait runs (a Keychain lane, a child process, a lease's SQLite work or its first lock
/// attempt), whose answer would come on its own and make the host busy after it had answered. `settle` answers with
/// the number of exchanges on the wire, and with a number of exchanges it also waits until the coordinator has exactly
/// that many, so a response the server delivered before the answer's count was read is consumed before the test moves
/// any clock. An exchange's callers count busy before it leaves the table and stay busy until they park again
/// (`Exchange`), and the count is read only between two activity snapshots that show the host settled with no
/// quiescence in between: no task was busy at any moment of the read, so a completion that ran on a transport's thread
/// after the host settled (claiming its caller, then lowering the count) makes the read inconsistent and settle waits
/// again. The answer carries that count, never one read later: a count read after a response arrived would show the
/// exchange gone while its caller still works on the answer, and a timeline that matched it with the listener's
/// (which had already written the answer) would read the host as settled while it was busy (2026-11-13: a host answered
/// no exchange in flight with a sync batch running, and the test read its account before the batch was applied). It
/// loops:
///
/// ```
/// settled; host stayed settled across the count read:
///              no n given     → answer the count
///              exchanges == n → answer
///              exchanges > n  → wait until at most n are on the wire, then again
///              exchanges < n  → refuse: nothing that runs can start another without a stimulus
///          a task was busy around the read → again
/// ```
///
/// Every wait is event-driven: quiescence is resumed by the task whose park makes it, the exchange count by the
/// completion that lowers it. Called from an untracked task (a control line).
struct HostQuiescence: Sendable {
    /// The host's manual clocks and the activity their tasks are counted in.
    let time: ManualTimeSource
    /// The coordinator's exchanges on the wire.
    let exchanges: any ExchangeCount

    /// Returns the exchanges on the wire once the host is quiescent and stayed so across the count's read, and when
    /// `target` is given, once that count is exactly `target`.
    @discardableResult
    func settle(untilExchanges target: Int?) async throws(ControlFailure) -> Int {
        while true {
            try await settled()
            guard case .read(let count) = steadyCount() else {
                continue
            }
            guard let target, count != target else {
                return count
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

    /// Moves the clocks deadline by deadline towards `duration` (`asleep`: the continuous clock only, so only continuous
    /// deadlines bound a step), settling after each wake, and stops after the first wake that left a different number
    /// of exchanges on the wire or of posts (`posts()`, the `signal` events written) than the host had when the advance
    /// began; returns how far the clocks moved, rounded up to the next whole millisecond (the host moves the rest of
    /// that millisecond too, so its clocks stand on the millisecond the answer names).
    ///
    /// A timeline lets a host advance alone like this while no other host and no listener has a deadline before the
    /// end, with the host's listener frozen: a request the host starts parks at its listener, so it is on the wire when
    /// the count is read and the advance stops there, and the timeline brings every other clock to the instant the host
    /// reached before the request goes on (ES 1.13.8).
    func advanceAlone(by duration: Duration, asleep: Bool, posts: () -> Int) async throws(ControlFailure) -> Duration {
        try await settled()
        let exchangesBefore = exchanges.current
        let postsBefore = posts()
        var moved = Duration.zero
        while moved < duration {
            let rest = duration - moved
            let step = nextWake(asleep: asleep).map { min(max($0, Self.smallestStep), rest) } ?? rest
            if asleep {
                await time.sleepMachine(for: step)
            } else {
                await time.advance(by: step)
            }
            try await settled()
            moved += step
            if exchanges.current != exchangesBefore || posts() != postsBefore {
                break
            }
        }
        let whole = min(duration, .milliseconds(HostDurations.millisecondsReaching(moved)))
        if whole > moved {
            if asleep {
                await time.sleepMachine(for: whole - moved)
            } else {
                await time.advance(by: whole - moved)
            }
            try await settled()
        }
        return whole
    }

    /// The step a wake-by-wake advance never goes below, so a deadline already due cannot hold it in place.
    private static let smallestStep = Duration.nanoseconds(1)

    /// The advance that wakes the next sleeper that can wake: any while awake, a continuous one while the machine sleeps.
    private func nextWake(asleep: Bool) -> Duration? {
        guard asleep else {
            return time.nextDeadline?.after
        }
        return time.clock(of: .continuous).nextDeadline?.after
    }

    /// The external waits only something outside the process ends: a request on the wire, the agent's standby on
    /// `app.lock` and a lease acquisition waiting for another holder.
    static let outsideWaits: Set<String> = [RequestCoordinator.exchangeWaitSource, RoleLock.appStandbyWaitSource, FileLeaseAcquirer.holderWaitSource]

    /// Returns once no tracked task is busy and every external wait is one of `outsideWaits`.
    private func settled() async throws(ControlFailure) {
        guard case .reached = await time.activity.quiescent(waitingOnlyOn: Self.outsideWaits) else {
            throw .hostFailure("settle was cancelled")
        }
    }

    /// The exchanges on the wire, read while the host stays settled: the activity is snapshotted before and after the
    /// read, and the read counts only when both snapshots show no busy task and only `outsideWaits`, with the same
    /// number of quiescences (every task that became busy in between and parked again added one). A completion between
    /// `settled()` and the read claims its callers busy before it lowers the count, so it shows in one of the two
    /// snapshots and the read is `.moved`.
    private func steadyCount() -> SteadyCount {
        let before = time.activity.snapshot
        let count = exchanges.current
        let after = time.activity.snapshot
        guard let before, let after else {
            return .read(count)
        }
        let steady = before.busy == 0 && after.busy == 0 && before.quiescences == after.quiescences
            && after.external.allSatisfy(Self.outsideWaits.contains)
        return steady ? .read(count) : .moved
    }

    /// The answer of `settle`: the reading once the host settled (`settle(untilExchanges:)`), with the exchanges on the
    /// wire as the settle read them while the host stayed settled.
    func settledReading(untilExchanges target: Int?) async throws(ControlFailure) -> JSONValue {
        return reading(exchangesInFlight: try await settle(untilExchanges: target))
    }

    /// The clocks, the next deadline, the busy tasks and the exchanges on the wire, read now: `{"continuous": ms,
    /// "suspending": ms, "nextDeadline": ms or null, "nextDeadlineClock": "continuous" or "suspending" (absent with no
    /// deadline), "sleepers": n, "running": [labels], "exchangesInFlight": n}`. `nextDeadline` is the awake advance, in
    /// whole milliseconds rounded up, that wakes the first sleeper.
    var reading: JSONValue {
        reading(exchangesInFlight: exchanges.current)
    }

    /// The reading now, with `exchangesInFlight` as given.
    private func reading(exchangesInFlight: Int) -> JSONValue {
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
        let activity = time.activity.snapshot
        members.append(JSONObject.Member(key: "liveTasks", value: .number(JSONNumber(Int64(activity?.live ?? 0)))))
        let running = activity?.running ?? []
        members.append(JSONObject.Member(key: "running", value: .array(running.map { .string($0) })))
        members.append(JSONObject.Member(key: "exchangesInFlight", value: .number(JSONNumber(Int64(exchangesInFlight)))))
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

/// What one consistent read of the exchange count found.
private enum SteadyCount {
    /// The host stayed settled across the read: the count then.
    case read(Int)
    /// A task was busy around the read, so the count may belong to a host that is not settled: settle again.
    case moved
}

/// A consistent view of in-flight requests, including a way to wait for them to finish.
protocol ExchangeCount: Sendable {
    /// The exchanges on the wire now.
    var current: Int { get }
    /// Returns `.reached` once at most `limit` are on the wire, resumed by the completion that makes it, or `.cancelled`
    /// when the calling task is cancelled first.
    func untilLive(atMost limit: Int) async -> ActivityWaitEnd
}

extension RequestCoordinator: ExchangeCount {
    nonisolated var current: Int { exchangesInFlight }

    nonisolated func untilLive(atMost limit: Int) async -> ActivityWaitEnd {
        while !Task.isCancelled {
            let generation = exchangeChanges
            if exchangesInFlight <= limit { return .reached }
            await exchangeChange(since: generation)
        }
        return .cancelled
    }
}

import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// Fabric without a network, at the proxy (PN-S7, PN-S22, PN-S30, PN-S32): every new request is swallowed (`blackHole`
/// on every path, whatever connection it arrives on, which closing the listening socket would not cover for kept-alive
/// connections). A long poll already at the server when the network goes is flushed by a marker message the caller
/// sends, and the network counts as gone once that long poll has finished and the owner's next `/sync` has been
/// swallowed (the proxy log's fault list says which requests a rule applied to), so nothing reaches the owner
/// afterwards until the network comes back. When no long poll was in flight, the marker arrives after the outage.
///
/// Coming back removes the rule and delivers `didWake` to the hosts, which cancels their swallowed requests at once
/// (a wake starts a network epoch, PN 1.3.6), so the next request goes out without waiting for a deadline.
struct Offline: Sendable {
    /// The scenario.
    let scenario: SystemScenario
    /// The swallowing rule.
    let rule: ProxyRuleID

    /// Takes the network away from the owner `host` of `account`, sending the marker `flush` to drain its long poll.
    static func begin(
        _ scenario: SystemScenario, account: SystemAccount, through host: SystemHost, flush: @Sendable () async throws -> EventId
    ) async throws -> Offline {
        let mark = try await scenario.logMark()
        let rule = try await scenario.proxy.addRule(.any, .blackHole)
        _ = try await flush()
        try await eventually("the owner's sync is swallowed", timeout: .seconds(90), interval: .milliseconds(50)) {
            let syncs = try await scenario.proxy.log().filter { $0.path == SystemSync.path }
            let open = syncs.contains { $0.progress == .inFlight && !$0.faults.contains("black_hole") }
            let swallowed = syncs.contains { $0.index >= mark && $0.faults.contains("black_hole") }
            return !open && swallowed
        }
        return Offline(scenario: scenario, rule: rule)
    }

    /// Brings the network back and wakes `hosts`.
    func end(waking hosts: [SystemHost]) async throws {
        try await scenario.proxy.removeRule(rule)
        for host in hosts where !host.hasExited {
            try await host.command("wake")
        }
    }
}

/// A night long enough that the next response's observation window exceeds the 120 s live bound (PN 1.3.4): the
/// network goes (`Offline`), and `end` jumps the owner's clocks by `length` instead of waiting it out, then skews every
/// event's age by `skew` at the proxy, brings the network back and delivers `didWake`. The owner's receipts, and so the
/// window from the last response before the night to the first one after it, are on its host clock (backbone 3.7,
/// CR-W6-4), so the jump opens the window over the bound at once, however loaded the machine is; request deadlines
/// stay on the system clock, because the server is real.
///
/// A sleeping machine (`begin`) gets `willSleep` and a jump of the continuous clock only (`advanceClock` with
/// `asleep`), as a sleep moves it; an awake one (`awake`) jumps both clocks, as the awake time of an outage does.
///
/// The skew makes every event of the morning's response older than the bound whatever moment nio sent it, as a whole
/// night would (the jump moves only the owner's clocks, never the server's ages), while the clamp to the window keeps
/// ages below the 24 h and 7-day limits of PN 1.7.5. A test that needs real ages instead (`skew: nil`) waits the real
/// time it needs itself, from `start`.
struct Night: Sendable {
    /// The network loss.
    let offline: Offline
    /// The owner whose clocks the night moves.
    let owner: SystemHost
    /// Whether the owner's machine sleeps through the night.
    let rest: NightRest
    /// When the last response before the night had been applied (the flush marker was placed), on the test's clock.
    let start: ContinuousClock.Instant
    /// How far the night moves the owner's clocks: past the 120 s live bound with a margin for the request that ends
    /// the night.
    static let length = Duration.seconds(130)

    /// Puts `host` to sleep and takes the network away after the marker `flush` sends.
    static func begin(
        _ scenario: SystemScenario, account: SystemAccount, through host: SystemHost, flush: @Sendable () async throws -> EventId
    ) async throws -> Night {
        try await host.command("sleep")
        let offline = try await Offline.begin(scenario, account: account, through: host, flush: flush)
        return Night(offline: offline, owner: host, rest: .asleep, start: ContinuousClock.now)
    }

    /// A night `owner` spends awake behind `offline`: an outage of the network only.
    static func awake(_ offline: Offline, owner: SystemHost) -> Night {
        Night(offline: offline, owner: owner, rest: .awake, start: ContinuousClock.now)
    }

    /// Ends the night: jumps the owner's clocks by its length, skews ages by `skew` (none when `nil`), restores the
    /// network and wakes `hosts`.
    func end(waking hosts: [SystemHost], skew: Duration? = .seconds(3_600)) async throws {
        var jump: [JSONObject.Member] = [JSONObject.Member(key: "milliseconds", value: .number(JSONNumber(HostDurations.milliseconds(Self.length))))]
        if rest == .asleep {
            jump.append(JSONObject.Member(key: "asleep", value: true))
        }
        try await owner.command("advanceClock", .object(JSONObject(members: jump)))
        if let skew {
            try await offline.scenario.proxy.setProfiles([.skewedAge(age: skew, timestamp: .zero - skew, date: nil)])
        }
        try await offline.end(waking: hosts)
    }
}

/// How the owner's machine spends a `Night`.
enum NightRest: Sendable, Equatable {
    /// Asleep: only the continuous clock moves.
    case asleep
    /// Awake: both clocks move.
    case awake
}

import FabricCore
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

/// A machine sleep long enough that the next response's observation window exceeds the 120 s live bound (PN 1.3.4):
/// the hosts get `willSleep`, the network goes (`Offline`), and `end` waits until 130 s of real time passed since the
/// last response (the window is measured on the process's real `ContinuousClock`, which the host's clock jumps do not
/// move), then skews every event's age by `skew` at the proxy, brings the network back and delivers `didWake`.
///
/// The skew makes every event of the morning's response older than the bound whatever moment nio sent it, as a whole
/// night would, while the clamp to the window keeps ages below the 24 h and 7-day limits of PN 1.7.5.
struct Night: Sendable {
    /// The network loss.
    let offline: Offline
    /// When the last response before the night had been applied (the flush marker was placed).
    let start: ContinuousClock.Instant
    /// The real time the night lasts at least.
    static let length = Duration.seconds(130)

    /// Puts `host` to sleep and takes the network away after the marker `flush` sends.
    static func begin(
        _ scenario: SystemScenario, account: SystemAccount, through host: SystemHost, flush: @Sendable () async throws -> EventId
    ) async throws -> Night {
        try await host.command("sleep")
        let offline = try await Offline.begin(scenario, account: account, through: host, flush: flush)
        return Night(offline: offline, start: ContinuousClock.now)
    }

    /// Ends the night: waits out its length, skews ages by `skew` (none when `nil`), restores the network and wakes
    /// `hosts`.
    func end(waking hosts: [SystemHost], skew: Duration? = .seconds(3_600)) async throws {
        let remaining = ContinuousClock.now.duration(to: start + Self.length)
        if remaining > .zero {
            try await Task.sleep(for: remaining)
        }
        if let skew {
            try await offline.scenario.proxy.setProfiles([.skewedAge(age: skew, timestamp: .zero - skew, date: nil)])
        }
        try await offline.end(waking: hosts)
    }
}

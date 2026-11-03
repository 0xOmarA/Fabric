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

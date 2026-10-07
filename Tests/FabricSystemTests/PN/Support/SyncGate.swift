import FabricCore
import FabricTestHarness
import Foundation

/// Makes several messages arrive in one sync response, deterministically (PN-S15, PN-S24, PN-S26): the proxy holds
/// the owner's next `/sync` continuation before forwarding it, on the scenario's virtual proxy clock, while nio sends;
/// opening the gate forwards the held request with its old `since`, so tuwunel answers every message at once.
///
/// The scenario must run with `SystemScenario.with(proxyClock: .virtual)`. A closed gate first lets the long poll in
/// flight return with a marker message the caller waits for, so the request it holds is the one after the marker; when
/// no long poll was in flight as the gate closed (the owner was between two requests), the request it held is let
/// through once, after the marker was sent, so it returns the marker.
///
/// ```swift
/// let gate = try await SyncGate.close(scenario, flushing: { try await bob.sendText("marker", to: room) }, ...)
/// try await bob.sendText("a", to: room)
/// try await gate.open()
/// ```
struct SyncGate: Sendable {
    /// The scenario.
    let scenario: SystemScenario
    /// The rule that holds continuations.
    let rule: ProxyRuleID
    /// How long the rule holds, on the virtual clock.
    static let hold = Duration.seconds(3_600)

    /// Holds the owner's continuations, sends a marker with `flush` and waits until the marker is placed through
    /// `host` and the following continuation is held.
    static func close(
        _ scenario: SystemScenario, account: SystemAccount, through host: SystemHost, flush: @Sendable () async throws -> EventId
    ) async throws -> SyncGate {
        let rule = try await scenario.proxy.addRule(SystemSync.continuation, .delay(hold, at: .request))
        let marker = try await flush()
        try await eventually("the marker is placed", timeout: .seconds(90), interval: .milliseconds(100)) {
            let states = (try? await host.eventStates([marker], account: account.key)) ?? []
            if states.first.map({ $0.placements >= 1 }) == true {
                return true
            }
            if !(try await scenario.proxy.pending().waitingMilliseconds.isEmpty) {
                try await scenario.proxy.advanceClock(by: hold)
            }
            return false
        }
        try await eventually("the next continuation is held", timeout: .seconds(60), interval: .milliseconds(50)) {
            !(try await scenario.proxy.pending().waitingMilliseconds.isEmpty)
        }
        return SyncGate(scenario: scenario, rule: rule)
    }

    /// Stops holding and forwards what was held.
    func open() async throws {
        try await scenario.proxy.removeRule(rule)
        try await scenario.proxy.advanceClock(by: Self.hold)
    }
}

/// Error-level records of a host in the unified log (backbone 7: every Fabric process logs under the bundle
/// identifier), read with `/usr/bin/log show`; a weaker oracle than an event, used where PN names a log entry as the
/// observable (PN-S15).
enum HostErrors {
    /// The error and fault records of process `pid` in the last `window`.
    static func records(of pid: Int32, window: Duration = .seconds(900)) throws -> [String] {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/log")
        process.arguments = [
            "show", "--style", "compact", "--last", "\(window.components.seconds)s", "--predicate",
            "processID == \(pid) AND subsystem == \"\(BuildIdentity.bundleIdentifier)\" AND (messageType == error OR messageType == fault)",
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).filter { $0.contains("[") && !$0.hasPrefix("Timestamp") }
    }
}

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

/// A `SyncGate` that also holds the server's answer to every continuation it lets through (PN-S16): the test forwards
/// the held request, acts while its answer waits at the proxy, and lets the answer through when it chooses. PN-S16
/// sends the room keys to the server while the batch's answer is held, so they are not in it and are already on the
/// server when the batch reaches Fabric: the next answer carries them at once, and how late they come after the batch
/// is the test's choice instead of the time nio takes to send them under load.
///
/// The proxy picks a request's faults when it arrives, so the faults meant for the held request alone (`batch`, such
/// as a rewrite of its answer) are added as the gate closes and removed once that request is forwarded. The flush
/// marker should then be sent in a room those faults do not touch. Like `SyncGate`, the scenario must run with
/// `SystemScenario.with(proxyClock: .virtual)`.
struct AnswerGate: Sendable {
    /// The scenario.
    let scenario: SystemScenario
    /// The rule that holds continuations before they are forwarded.
    let delay: ProxyRuleID
    /// The rule that holds the answers.
    let hold: ProxyRuleID
    /// The rules meant for the held request alone.
    let batch: [ProxyRuleID]
    /// The name of the held answers.
    let name: String

    /// Holds the owner's continuations and their answers under `name` with the `batch` faults, sends a marker with
    /// `flush` and waits until the marker is placed through `host` and the following continuation is held.
    static func close(
        _ scenario: SystemScenario, account: SystemAccount, through host: SystemHost, name: String, batch faults: [ProxyFault],
        flush: @Sendable () async throws -> EventId
    ) async throws -> AnswerGate {
        let delay = try await scenario.proxy.addRule(SystemSync.continuation, .delay(SyncGate.hold, at: .request))
        let hold = try await scenario.proxy.addRule(SystemSync.continuation, .hold(name: name, until: .release))
        var batch: [ProxyRuleID] = []
        for fault in faults {
            batch.append(try await scenario.proxy.addRule(SystemSync.continuation, fault))
        }
        let marker = try await flush()
        try await eventually("the marker is placed", timeout: .seconds(90), interval: .milliseconds(100)) {
            let states = (try? await host.eventStates([marker], account: account.key)) ?? []
            if states.first.map({ $0.placements >= 1 }) == true {
                return true
            }
            let pending = try await scenario.proxy.pending()
            if !pending.waitingMilliseconds.isEmpty {
                try await scenario.proxy.advanceClock(by: SyncGate.hold)
            }
            if pending.holds.contains(name) {
                try await scenario.proxy.release(name: name)
            }
            return false
        }
        try await eventually("the next continuation is held", timeout: .seconds(60), interval: .milliseconds(50)) {
            !(try await scenario.proxy.pending().waitingMilliseconds.isEmpty)
        }
        return AnswerGate(scenario: scenario, delay: delay, hold: hold, batch: batch, name: name)
    }

    /// Forwards the held request and returns once the server's answer to it is held; later continuations are
    /// forwarded as they come (their answers still held) and the `batch` faults touch none of them.
    func forward() async throws {
        try await scenario.proxy.removeRule(delay)
        for rule in batch {
            try await scenario.proxy.removeRule(rule)
        }
        try await scenario.proxy.advanceClock(by: SyncGate.hold)
        try await waitForAnswer()
    }

    /// Returns once an answer is held.
    func waitForAnswer() async throws {
        try await eventually("an answer to the owner's continuation is held", timeout: .seconds(60), interval: .milliseconds(20)) {
            try await scenario.proxy.pending().holds.contains(name)
        }
    }

    /// Lets the one held answer through; returns the instant just before it was let through. More than one held
    /// answer means the owner gave up on a request and repeated it, which the scenario does not expect.
    @discardableResult
    func release() async throws -> ContinuousClock.Instant {
        let instant = ContinuousClock.now
        let released = try await scenario.proxy.release(name: name)
        guard released == 1 else {
            throw HarnessFailure.timedOut(what: "the owner's held request: \(released) answers were held, so it gave up on it and asked again")
        }
        return instant
    }

    /// Stops holding answers and lets the held one through; returns the instant just before it was let through.
    @discardableResult
    func open() async throws -> ContinuousClock.Instant {
        try await scenario.proxy.removeRule(hold)
        return try await release()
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

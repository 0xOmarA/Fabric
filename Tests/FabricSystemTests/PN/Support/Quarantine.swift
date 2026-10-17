import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// A room delta made structurally defective at the proxy, so the owner quarantines it behind a `quarantined` gap (DC
/// 6.9, backbone 2.7: "injected ingest fault"): the room's `timeline` in every `/sync` continuation becomes a string.
/// The quarantine gap's fill reads the room's history through `/messages`, which the rule leaves alone.
///
/// A rule applies to the requests that start after it, so a long poll already at the server would return the room's
/// next event untouched; `inject(into:in:flushing:)` therefore drains that long poll with a marker in another room and
/// returns once a continuation the rule rewrites has started (requests an earlier outage swallowed stay open at the
/// proxy for good and are not long polls in flight).
struct Quarantine: Sendable {
    /// The scenario.
    let scenario: SystemScenario
    /// The rewriting rule.
    let rule: ProxyRuleID

    /// Starts making `room`'s deltas defective, for requests from now on (the owner is offline, so no long poll is in
    /// flight).
    static func inject(into room: RoomId, in scenario: SystemScenario) async throws -> Quarantine {
        let rule = try await scenario.proxy.addRule(SystemSync.continuation, .rewrite([.set(path: "rooms/join/\(room.rawValue)/timeline", value: "defective")]))
        return Quarantine(scenario: scenario, rule: rule)
    }

    /// Starts making `room`'s deltas defective and returns once the owner's long poll is one the rule rewrites, the
    /// one in flight before having been drained by the marker `flush` sends to another room.
    static func inject(into room: RoomId, in scenario: SystemScenario, flushing flush: @Sendable () async throws -> EventId) async throws -> Quarantine {
        let mark = try await scenario.logMark()
        let quarantine = try await inject(into: room, in: scenario)
        _ = try await flush()
        try await eventually("a rewritten long poll is in flight", timeout: .seconds(90), interval: .milliseconds(50)) {
            let syncs = try await scenario.proxy.log().filter { $0.path == SystemSync.path }
            let unrewrittenOpen = syncs.contains { $0.progress == .inFlight && !$0.faults.contains("rewrite") && !$0.faults.contains("black_hole") }
            let rewritten = syncs.contains { $0.index >= mark && $0.faults.contains("rewrite") }
            return !unrewrittenOpen && rewritten
        }
        return quarantine
    }

    /// Stops it.
    func stop() async throws {
        try await scenario.proxy.removeRule(rule)
    }

    /// Stops it and returns once no `/sync` the rule matched is in flight: the proxy matches rules when a request
    /// arrives, so the owner's long poll issued while the rule was active would still be rewritten when it returns, and
    /// the room's next delta quarantined again. The marker `flush` sends to another room drains that long poll.
    func stop(flushing flush: @Sendable () async throws -> EventId) async throws {
        try await scenario.proxy.removeRule(rule)
        _ = try await flush()
        try await eventually("no rewritten long poll is in flight", timeout: .seconds(90), interval: .milliseconds(50)) {
            let syncs = try await scenario.proxy.log().filter { $0.path == SystemSync.path }
            return !syncs.contains { $0.progress == .inFlight && $0.faults.contains("rewrite") }
        }
    }
}

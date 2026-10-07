import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// A room delta made structurally defective at the proxy, so the owner quarantines it behind a `quarantined` gap (DC
/// 6.9, backbone 2.7: "injected ingest fault"): the room's `timeline` in every `/sync` continuation becomes a string.
/// The quarantine gap's fill reads the room's history through `/messages`, which the rule leaves alone.
struct Quarantine: Sendable {
    /// The scenario.
    let scenario: SystemScenario
    /// The rewriting rule.
    let rule: ProxyRuleID

    /// Starts making `room`'s deltas defective.
    static func inject(into room: RoomId, in scenario: SystemScenario) async throws -> Quarantine {
        let rule = try await scenario.proxy.addRule(SystemSync.continuation, .rewrite([.set(path: "rooms/join/\(room.rawValue)/timeline", value: "defective")]))
        return Quarantine(scenario: scenario, rule: rule)
    }

    /// Stops it.
    func stop() async throws {
        try await scenario.proxy.removeRule(rule)
    }
}

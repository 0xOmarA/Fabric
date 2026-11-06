import FabricCore

/// Production code that arms a crash scope's test actions.
enum Pauses {
    /// Pauses at a point.
    static func pause(_ pause: CrashPause) async throws {
        let rule = CrashScopeRule(name: "sync.afterParse", match: .every, action: CrashScopeAction.pause(pause))
        _ = try await CrashPoints.withRules([rule], world: URL(filePath: "/")) { _ in 0 }
    }
}

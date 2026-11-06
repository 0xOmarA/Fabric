import FabricCore

/// Production-shaped code arms process-wide crash points; L25 judges only test code.
enum Crash {
    /// Arms a rule.
    static func arm(_ rule: CrashPointRule) {
        CrashPoints.arm(rule)
    }
}

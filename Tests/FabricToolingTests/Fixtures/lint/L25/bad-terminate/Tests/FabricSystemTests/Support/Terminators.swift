import FabricCore

/// Every spelling of a terminating crash-point rule.
enum Terminators {
    /// With the action's shorthand.
    static let short = CrashPointRule(name: "a", index: .any, action: .terminate)
    /// With the action's type, matched once.
    static let long = CrashPointRule(name: "b", index: .any, action: CrashPointAction.terminate)
    /// The action alone.
    static let action = CrashPointAction.terminate
    /// The constructor of the driver.
    static let made = CrashPointRule.terminating("c")
    /// Rule text.
    static let text = "sync.afterSegment(2)=terminate"
}

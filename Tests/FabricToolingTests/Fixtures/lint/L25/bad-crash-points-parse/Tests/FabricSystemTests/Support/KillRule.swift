import FabricCore

/// Builds the rule a host is launched with from text, which kills it at the point.
enum KillRule {
    /// The rule for `point`.
    static func rule(_ point: String) throws -> [CrashPointRule] {
        try CrashPoints.parse(point)
    }
}

internal import FabricCore
internal import Synchronization
internal import os

/// Logs each push-rule problem once per process (PN 1.6.2 "Unknown" and "Defaults", N11).
///
/// A ruleset is rebuilt whenever its account data changes and in every process that evaluates, so without
/// deduplication the same malformed rule would be logged on every rebuild. Rule IDs are logged hash-masked
/// like every Matrix identifier (room and sender rules are named by room and user IDs, BB 7.2). Nothing here
/// changes a decision: evaluation never reads this state.
enum RuleDiagnostics {
    /// Problems already logged in this process.
    private static let reported = Mutex<Set<RuleProblem>>([])

    /// Logs `problem` at `notice` unless this process logged it before.
    static func reportOnce(_ problem: RuleProblem) {
        let isNew = reported.withLock { $0.insert(problem).inserted }
        guard isNew else {
            return
        }
        switch problem {
        case .malformedRule(let kind, let ruleId):
            Log.push.notice("push rule skipped, malformed: kind \(kind, privacy: .public) rule \(ruleId, privacy: .private(mask: .hash))")
        case .unidentifiedRule(let kind, let byteCount):
            Log.push.notice("push rule skipped, malformed and without a rule ID: kind \(kind, privacy: .public), \(byteCount, privacy: .public) bytes")
        case .unevaluatedKind(let kind):
            Log.push.notice("push rule kind not evaluated: \(kind, privacy: .private)")
        case .divergentDefault(let ruleId):
            Log.push.notice("predefined push rule differs from the spec and is used as sent: \(ruleId, privacy: .public)")
        }
    }
}

/// One push-rule problem worth one log line per process.
enum RuleProblem: Hashable {
    /// A rule of `kind` with this ID is skipped because it or one of its conditions is malformed.
    case malformedRule(kind: String, ruleId: String)
    /// A malformed rule of `kind` whose ID cannot be read, identified by its size.
    case unidentifiedRule(kind: String, byteCount: Int)
    /// A kind of rule this build does not evaluate.
    case unevaluatedKind(String)
    /// A predefined rule whose actions differ from the spec's.
    case divergentDefault(ruleId: String)
}

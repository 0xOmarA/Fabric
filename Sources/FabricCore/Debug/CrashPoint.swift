internal import Foundation
internal import os
internal import Synchronization

/// A named place where a debug build can be made to die or fail on purpose (backbone 11, DC 20.3).
///
/// Crash tests kill a process at every point of a pipeline (`sync.afterSegment(k)`, `intent.afterLocalCommit`)
/// and check that the next owner converges without loss or duplicates (BB-A4, PN-S4). Code calls
/// `reach()` at the point; nothing happens unless a rule armed it, through `CrashPoints.arm` in process or
/// the `FABRIC_CRASH_POINTS` environment value of a spawned host. Release builds never act on rules.
///
/// ```swift
/// if CrashPoint("sync.afterSegment", index: k).reach() == .fail { throw .injected }
/// ```
package struct CrashPoint: Sendable, Hashable {
    /// The dotted name, such as `sync.afterSegment`.
    package let name: String
    /// The occurrence index for points that repeat within one operation.
    package let index: CrashPointIndex

    /// A point without an index.
    package init(_ name: String) {
        self.name = name
        index = .none
    }

    /// A repeating point at occurrence `index`.
    package init(_ name: String, index: Int) {
        self.name = name
        self.index = .at(index)
    }

    /// The point as written in rules: `name` or `name(k)`.
    package var text: String {
        switch index {
        case .none: name
        case .at(let value): "\(name)(\(value))"
        }
    }

    /// Reaches the point: an armed `terminate` rule kills the process with `SIGKILL` (no cleanup runs,
    /// B6); an armed `fail` rule returns `.fail` for the caller to throw its own injected failure.
    ///
    /// A process whose `FABRIC_CRASH_POINTS` value did not parse exits with `EX_CONFIG` at the first point
    /// it reaches, whatever the point: a crash test with a typo in its rule then fails visibly (the driver
    /// sees an exit status where it expected `SIGKILL`) instead of passing without the crash happening.
    package func reach() -> CrashPointOutcome {
        #if DEBUG
            switch CrashPoints.decision(for: self) {
            case .proceed:
                return .proceed
            case .fail:
                return .fail
            case .terminate:
                kill(getpid(), SIGKILL)
                _exit(EXIT_FAILURE)
            case .refuseMalformedEnvironment(let error):
                Log.launch.fault(
                    "exiting at crash point \(text, privacy: .public): \(CrashPoints.environmentVariable, privacy: .public) is malformed (\(error.entry, privacy: .public))"
                )
                _exit(EX_CONFIG)
            }
        #else
            return .proceed
        #endif
    }
}

/// Whether a crash point carries an occurrence index.
package enum CrashPointIndex: Sendable, Hashable {
    /// The point happens once per operation.
    case none
    /// The point's occurrence index.
    case at(Int)
}

/// What the caller of `reach()` does next.
package enum CrashPointOutcome: Sendable, Equatable {
    /// Continue normally.
    case proceed
    /// Throw the caller's injected failure.
    case fail
}

/// The process-wide crash-point configuration: the rules armed so far, starting with the environment's.
package enum CrashPoints {
    /// The environment value a spawned process reads its rules from, such as
    /// `sync.afterSegment(2)=terminate,sync.afterParse=fail` (the action defaults to `terminate`; a name
    /// without an index, or with `(*)`, matches every occurrence).
    package static let environmentVariable = "FABRIC_CRASH_POINTS"

    /// The arming state, read from the environment on first use.
    private static let arming = Mutex<CrashPointArming>(environmentArming())

    /// Arms a rule in this process; a process whose environment rules were malformed stays refused.
    package static func arm(_ rule: CrashPointRule) {
        arming.withLock { $0 = $0.arming(rule) }
    }

    /// Removes every rule whose name is `name`.
    package static func disarm(name: String) {
        arming.withLock { $0 = $0.disarming(name: name) }
    }

    /// What reaching `point` does under the current arming.
    static func decision(for point: CrashPoint) -> CrashPointDecision {
        arming.withLock { $0.decision(for: point) }
    }

    /// Parses the environment format.
    package static func parse(_ text: String) throws(CrashPointRuleError) -> [CrashPointRule] {
        try text.split(separator: ",").map { entry throws(CrashPointRuleError) in
            try CrashPointRule(parsing: entry.trimmingCharacters(in: .whitespaces))
        }
    }

    /// The arming of this process's environment, with a `fault` logged when the value does not parse, so
    /// the refusal is visible in the log as well as in the exit status.
    private static func environmentArming() -> CrashPointArming {
        let arming = CrashPointArming(environment: ProcessInfo.processInfo.environment[environmentVariable])
        if case .malformedEnvironment(let error) = arming {
            Log.launch.fault(
                "\(environmentVariable, privacy: .public) is malformed at \(error.entry, privacy: .public); crash points refuse to proceed"
            )
        }
        return arming
    }
}

/// The crash-point configuration of one process.
///
/// A malformed `FABRIC_CRASH_POINTS` value is its own state rather than an empty rule list, so it fails
/// closed: every point refuses, and arming more rules in process cannot hide the typo.
package enum CrashPointArming: Sendable, Equatable {
    /// Rules in arming order; the last matching rule wins.
    case rules([CrashPointRule])
    /// The environment value did not parse.
    case malformedEnvironment(CrashPointRuleError)

    /// The arming described by an environment value; an absent value arms nothing.
    package init(environment text: String?) {
        do {
            self = .rules(try CrashPoints.parse(text ?? ""))
        } catch {
            self = .malformedEnvironment(error)
        }
    }

    /// This arming with `rule` added last.
    package func arming(_ rule: CrashPointRule) -> CrashPointArming {
        switch self {
        case .rules(let rules): .rules(rules + [rule])
        case .malformedEnvironment: self
        }
    }

    /// This arming without the rules named `name`.
    package func disarming(name: String) -> CrashPointArming {
        switch self {
        case .rules(let rules): .rules(rules.filter { $0.name != name })
        case .malformedEnvironment: self
        }
    }

    /// What reaching `point` does: the action of the last matching rule, or a refusal for every point when
    /// the environment was malformed.
    package func decision(for point: CrashPoint) -> CrashPointDecision {
        switch self {
        case .rules(let rules):
            switch rules.last(where: { $0.matches(point) })?.action {
            case .some(.terminate): .terminate
            case .some(.fail): .fail
            case .none: .proceed
            }
        case .malformedEnvironment(let error):
            .refuseMalformedEnvironment(error)
        }
    }
}

/// What `reach()` does at one point.
package enum CrashPointDecision: Sendable, Equatable {
    /// No rule matches.
    case proceed
    /// A matching rule asks the caller to fail.
    case fail
    /// A matching rule kills the process with `SIGKILL`.
    case terminate
    /// The environment's rules were malformed: exit with `EX_CONFIG`.
    case refuseMalformedEnvironment(CrashPointRuleError)
}

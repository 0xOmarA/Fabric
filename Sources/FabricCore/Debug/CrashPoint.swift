internal import Foundation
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
    package func reach() -> CrashPointOutcome {
        #if DEBUG
            switch CrashPoints.action(for: self) {
            case .some(.terminate):
                kill(getpid(), SIGKILL)
                _exit(EXIT_FAILURE)
            case .some(.fail):
                return .fail
            case .none:
                return .proceed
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

/// What an armed rule does at a matching point.
package enum CrashPointAction: Sendable, Equatable {
    /// Kill the process with `SIGKILL`.
    case terminate
    /// Make `reach()` return `.fail`.
    case fail
}

/// Which occurrences of a point a rule matches.
package enum CrashPointIndexPattern: Sendable, Equatable {
    /// Every occurrence, and points without an index.
    case any
    /// Only this occurrence.
    case exactly(Int)
}

/// One armed rule.
package struct CrashPointRule: Sendable, Equatable {
    /// The point name to match.
    package let name: String
    /// The occurrences to match.
    package let index: CrashPointIndexPattern
    /// What happens on a match.
    package let action: CrashPointAction

    /// A rule.
    package init(name: String, index: CrashPointIndexPattern, action: CrashPointAction) {
        self.name = name
        self.index = index
        self.action = action
    }

    /// Whether the rule applies to `point`.
    package func matches(_ point: CrashPoint) -> Bool {
        guard name == point.name else {
            return false
        }
        switch (index, point.index) {
        case (.any, _): return true
        case (.exactly(let wanted), .at(let actual)): return wanted == actual
        case (.exactly, .none): return false
        }
    }
}

/// The process-wide set of armed crash-point rules.
package enum CrashPoints {
    /// The environment value a spawned process reads its rules from, such as
    /// `sync.afterSegment(2)=terminate,sync.afterParse=fail` (the action defaults to `terminate`; a name
    /// without an index, or with `(*)`, matches every occurrence).
    package static let environmentVariable = "FABRIC_CRASH_POINTS"

    /// Rules armed so far, starting with the environment's.
    private static let armed = Mutex<[CrashPointRule]>(
        (try? parse(ProcessInfo.processInfo.environment[environmentVariable] ?? "")) ?? [])

    /// Arms a rule in this process.
    package static func arm(_ rule: CrashPointRule) {
        armed.withLock { $0.append(rule) }
    }

    /// Removes every rule whose name is `name`.
    package static func disarm(name: String) {
        armed.withLock { rules in rules.removeAll { $0.name == name } }
    }

    /// The action of the last armed rule matching `point`; `nil` when no rule matches.
    static func action(for point: CrashPoint) -> CrashPointAction? {
        armed.withLock { rules in rules.last { $0.matches(point) }?.action }
    }

    /// Parses the environment format.
    package static func parse(_ text: String) throws(CrashPointRuleError) -> [CrashPointRule] {
        var rules: [CrashPointRule] = []
        for entry in text.split(separator: ",") {
            rules.append(try rule(String(entry).trimmingCharacters(in: .whitespaces)))
        }
        return rules
    }

    /// Parses one `name[(k|*)][=terminate|fail]` entry.
    private static func rule(_ entry: String) throws(CrashPointRuleError) -> CrashPointRule {
        let sides = entry.split(separator: "=", maxSplits: 1).map(String.init)
        guard let point = sides.first, !point.isEmpty else {
            throw .malformed(entry)
        }
        let action: CrashPointAction =
            switch sides.dropFirst().first {
            case .none, .some("terminate"): .terminate
            case .some("fail"): .fail
            case .some: throw .malformed(entry)
            }
        guard let open = point.firstIndex(of: "(") else {
            return CrashPointRule(name: point, index: .any, action: action)
        }
        guard point.hasSuffix(")") else {
            throw .malformed(entry)
        }
        let name = String(point[..<open])
        let inner = point[point.index(after: open)..<point.index(before: point.endIndex)]
        if inner == "*" {
            return CrashPointRule(name: name, index: .any, action: action)
        }
        guard let value = Int(inner), !name.isEmpty else {
            throw .malformed(entry)
        }
        return CrashPointRule(name: name, index: .exactly(value), action: action)
    }
}

/// Why a crash-point rule text was refused.
package enum CrashPointRuleError: Error, Sendable, Equatable {
    /// The entry is not `name[(k|*)][=terminate|fail]`.
    case malformed(String)
}

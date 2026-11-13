/// One armed crash-point rule, written `name[(k|*)][=terminate|fail|trap]` in `FABRIC_CRASH_POINTS`.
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

    /// Parses one `name[(k|*)][=terminate|fail|trap]` entry; the action defaults to `terminate`.
    init(parsing entry: String) throws(CrashPointRuleError) {
        let sides = entry.split(separator: "=", maxSplits: 1).map(String.init)
        guard let point = sides.first, !point.isEmpty else {
            throw .malformed(entry)
        }
        let action: CrashPointAction =
            switch sides.dropFirst().first {
            case .none, .some("terminate"): .terminate
            case .some("fail"): .fail
            case .some("trap"): .trap
            case .some: throw .malformed(entry)
            }
        guard let open = point.firstIndex(of: "(") else {
            guard Self.isPointName(point) else {
                throw .malformed(entry)
            }
            self.init(name: point, index: .any, action: action)
            return
        }
        let name = String(point[..<open])
        guard point.hasSuffix(")"), Self.isPointName(name) else {
            throw .malformed(entry)
        }
        let inner = point[point.index(after: open)..<point.index(before: point.endIndex)]
        if inner == "*" {
            self.init(name: name, index: .any, action: action)
            return
        }
        guard let value = Int(inner) else {
            throw .malformed(entry)
        }
        self.init(name: name, index: .exactly(value), action: action)
    }

    /// Whether `text` can name a point: dotted ASCII words such as `sync.afterSegment`, so a stray bracket
    /// or separator in a rule is refused instead of becoming part of a name no point ever has.
    private static func isPointName(_ text: String) -> Bool {
        !text.isEmpty
            && text.utf8.allSatisfy { byte in
                switch byte {
                case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                    UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "."), UInt8(ascii: "_"):
                    true
                default:
                    false
                }
            }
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

/// What an armed rule does at a matching point.
package enum CrashPointAction: Sendable, Equatable {
    /// Kill the process with `SIGKILL`.
    case terminate
    /// Make `reach()` return `.fail`.
    case fail
    /// Stop the process with the trap instruction in `CrashPoints.trap(at:)`, as a Swift runtime trap does: a real crash,
    /// which a test copy's crash file reports by its frame (backbone 1.6.1) and which, without it, macOS reports as any
    /// crash.
    case trap
}

/// Which occurrences of a point a rule matches.
package enum CrashPointIndexPattern: Sendable, Equatable {
    /// Every occurrence, and points without an index.
    case any
    /// Only this occurrence.
    case exactly(Int)
}

/// Why a crash-point rule text was refused.
package enum CrashPointRuleError: Error, Sendable, Equatable {
    /// The entry is not `name[(k|*)][=terminate|fail]`.
    case malformed(String)

    /// The refused entry, logged as given (rule text is test configuration, never user data).
    package var entry: String {
        switch self {
        case .malformed(let entry): entry
        }
    }
}

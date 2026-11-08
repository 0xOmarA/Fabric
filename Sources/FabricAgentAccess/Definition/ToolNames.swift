/// A tool's wire name (agent access 5.3): `^[a-z][a-z0-9_]{2,47}$`, unique in the catalog. Written as a literal in the
/// tool's file; the catalog checks the grammar when it builds, so a bad name never ships. Past the protocol edge this
/// is the only form a tool name takes (rule 4 of 1.2).
package struct ToolName: Sendable, Hashable, Comparable, ExpressibleByStringLiteral, CustomStringConvertible {
    /// The name.
    package let rawValue: String

    /// A name from a literal in a tool's file.
    package init(stringLiteral value: StaticString) {
        rawValue = value.description
    }

    /// A name the client sent, for the catalog's one dictionary lookup.
    package init(wire: String) {
        rawValue = wire
    }

    /// Whether the name matches the grammar.
    package var isValid: Bool {
        let scalars = Array(rawValue.unicodeScalars)
        guard (3...48).contains(scalars.count), let first = scalars.first, ("a"..."z").contains(first) else {
            return false
        }
        return scalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" }
    }

    /// The name.
    package var description: String { rawValue }

    /// Names sort as text, the listing order of descriptors that share nothing else.
    package static func < (lhs: ToolName, rhs: ToolName) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// What the model reads about a tool (agent access 5.3): purpose, when to use it, what it returns, what to call next.
/// A `StaticString`, so it can never carry user text; at most 1,200 characters (lint L33, AA-L3, checked again by the
/// catalog).
package struct ToolDescription: Sendable, Hashable, ExpressibleByStringLiteral {
    /// The longest description the catalog accepts.
    package static let maximumCharacters = 1_200

    /// The text.
    package let text: String

    /// A description from a literal.
    package init(stringLiteral value: StaticString) {
        text = value.description
    }
}

/// The longest a body may run (agent access 5.3, 5.9): 20 seconds unless a tool says otherwise.
package struct ToolDeadline: Sendable, Hashable {
    /// The bound.
    package let duration: Duration

    /// A deadline of `seconds`.
    package static func seconds(_ seconds: Int64) -> ToolDeadline {
        ToolDeadline(duration: .seconds(seconds))
    }

    /// The default.
    package static let standard = ToolDeadline.seconds(20)
}

/// A tool's latency class (agent access 14): the work AA-B5's count holds it to, and the target its reported figure
/// is compared with.
package enum LatencyClass: String, Sendable, Hashable, CaseIterable {
    /// A read of local stores.
    case storeRead
    /// A read of local stores that decrypts.
    case storeReadDecrypting
    /// A read that asks the homeserver.
    case homeserverRead
    /// A command up to its arrival in the inbox.
    case commandToInbox
    /// A wait.
    case wait
}

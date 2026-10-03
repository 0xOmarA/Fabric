package import FabricJSON

/// The path of an event property in a push condition's `key`, parsed once when the rule is decoded (spec
/// appendix "Dot-separated property paths", PN 1.6.2 "Paths", N11).
///
/// An unescaped `.` separates property names; `\.` is a literal dot and `\\` a literal backslash inside a
/// name; any other backslash sequence stays as written (`\x` is a backslash followed by `x`). Every string
/// is a valid path, so parsing never fails, and empty names (`a..b`) are kept because JSON allows an empty
/// key. Lookups walk the event's `JSONView` member by member, never a re-encoded copy.
///
/// ```swift
/// let path = DottedPath("content.m\\.relates_to.rel_type")
/// path.names == ["content", "m.relates_to", "rel_type"]
/// ```
package struct DottedPath: Sendable, Hashable {
    /// The path as written in the rule.
    package let source: String
    /// The unescaped property names, outermost first.
    package let names: [String]

    /// Parses `source` under the appendix grammar.
    package init(_ source: String) {
        self.source = source
        names = Self.parse(source)
    }

    /// Whether this is `content.body`, the one key the spec matches by word-bounded substring.
    package var isContentBody: Bool {
        isExactly(["content", "body"])
    }

    /// Whether the names are exactly `expected`, byte for byte.
    package func isExactly(_ expected: [String]) -> Bool {
        names.elementsEqual(expected) { $0.utf8.elementsEqual($1.utf8) }
    }

    /// Whether the names begin with `prefix`, byte for byte.
    package func starts(with prefix: [String]) -> Bool {
        names.starts(with: prefix) { $0.utf8.elementsEqual($1.utf8) }
    }

    /// The value at this path inside `root`; `nil` when a name is missing or an intermediate value is not
    /// an object.
    package func value(in root: JSONView) -> JSONView? {
        names.reduce(Optional(root)) { current, name in current?[JSONKey(name)] }
    }

    /// Paths compare by their names, byte for byte (`content.m\.x` and a path with the same names written
    /// differently are the same property).
    package static func == (lhs: DottedPath, rhs: DottedPath) -> Bool {
        lhs.names.elementsEqual(rhs.names) { $0.utf8.elementsEqual($1.utf8) }
    }

    /// Hashes the names, consistently with `==`.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(names)
    }

    /// Splits `source` on unescaped dots and resolves the two escapes in one pass over its characters.
    private static func parse(_ source: String) -> [String] {
        let scan = source.reduce(into: PathScan()) { scan, character in
            scan.consume(character)
        }
        return scan.finished()
    }
}

/// The state of one left-to-right pass over a dotted path.
private struct PathScan {
    /// Names completed so far.
    var names: [String] = []
    /// The name being read.
    var current = ""
    /// Whether the previous character was an unconsumed backslash.
    var escape = EscapeState.none

    /// Reads one character of the path.
    mutating func consume(_ character: Character) {
        switch (escape, character) {
        case (.pending, "."), (.pending, "\\"):
            current.append(character)
            escape = .none
        case (.pending, _):
            current.append("\\")
            escape = .none
            consume(character)
        case (.none, "\\"):
            escape = .pending
        case (.none, "."):
            names.append(current)
            current = ""
        case (.none, _):
            current.append(character)
        }
    }

    /// The names, with a trailing lone backslash kept literally.
    func finished() -> [String] {
        switch escape {
        case .pending: names + [current + "\\"]
        case .none: names + [current]
        }
    }
}

/// Whether a backslash is waiting for the character it escapes.
private enum EscapeState {
    /// No backslash pending.
    case none
    /// The previous character was a backslash.
    case pending
}

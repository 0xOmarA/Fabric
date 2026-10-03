/// An object key compared by its UTF-8 bytes (backbone 8.1 "byte-exact keys").
///
/// Swift's `String` equality merges canonically equivalent strings, so `"é"` precomposed and decomposed
/// would collide as dictionary keys; JSON and Matrix treat them as different keys, and so does this
/// type. Hashing goes through the `String` hash, which is consistent with byte equality.
package struct JSONKey: Sendable, Hashable, Comparable, ExpressibleByStringLiteral {
    /// The key text.
    package let rawValue: String

    /// Wraps a key.
    package init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    /// Wraps a key literal.
    package init(stringLiteral value: String) {
        self.init(value)
    }

    /// Byte equality.
    package static func == (lhs: JSONKey, rhs: JSONKey) -> Bool {
        lhs.rawValue.utf8.elementsEqual(rhs.rawValue.utf8)
    }

    /// Byte order, which is Unicode code point order (the order canonical JSON sorts by).
    package static func < (lhs: JSONKey, rhs: JSONKey) -> Bool {
        lhs.rawValue.utf8.lexicographicallyPrecedes(rhs.rawValue.utf8)
    }

    /// Hashes the text.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(rawValue)
    }
}

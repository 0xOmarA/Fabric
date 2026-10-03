package import FabricJSON

/// An identifier that is equal and ordered by its UTF-8 bytes (backbone 8.5).
///
/// Swift's `String` equality merges canonically equivalent strings (`é` precomposed equals `e` plus a
/// combining accent); Matrix identifiers are byte strings, so two IDs that differ only in normalisation are
/// different rooms, users or events. Conforming types get byte equality, byte order (which is code point
/// order) and hashing through the `String` hash, which is consistent with byte equality, from this
/// protocol; they only store `rawValue` and validate it in their initialisers.
package protocol ByteIdentified: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The identifier text exactly as received or created.
    var rawValue: String { get }
}

/// Byte identity, hashing, description and JSON encoding shared by every identifier.
extension ByteIdentified {
    /// Byte equality.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue.utf8.elementsEqual(rhs.rawValue.utf8)
    }

    /// Byte order.
    package static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue.utf8.lexicographicallyPrecedes(rhs.rawValue.utf8)
    }

    /// Hashes the text.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(rawValue)
    }

    /// The identifier text; log it with `.private(mask: .hash)` (backbone 7.2).
    package var description: String { rawValue }

    /// The identifier as a JSON string.
    package func jsonValue() -> JSONValue {
        .string(rawValue)
    }
}

/// Decoding of identifiers from JSON strings through their lenient constructor.
enum IdentifierDecoding {
    /// Decodes a JSON string with `make`, reporting a construction failure as a constraint violation named
    /// `identifier.<kind>.<reason>`, so an item with a bad identifier decodes as `malformed` (8.5).
    static func decode<Identifier>(
        _ json: JSONView, kind: String, _ make: (String) throws(IdentifierError) -> Identifier
    ) throws(JSONDecodingError) -> Identifier {
        let text = try json.string()
        do {
            return try make(text)
        } catch {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "identifier.\(kind).\(error.ruleName)")))
        }
    }
}

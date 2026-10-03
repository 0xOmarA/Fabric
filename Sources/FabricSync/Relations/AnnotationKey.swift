internal import Foundation

/// An annotation key as sent and the grouping key derived from it (DC 8.4, `event_relation.key`, `key_norm`).
///
/// Reactions are grouped by the key in NFC with every variation selector removed, so `👍` and `👍️` (with
/// U+FE0F) count as one reaction while the key as sent stays for display and for the redaction of the
/// user's own reaction. Equality is by UTF-8 bytes, like identifiers (backbone 8.5): Swift's `String`
/// equality would merge canonically equivalent keys before the normalisation decides.
///
/// ```swift
/// AnnotationKey(sent: "👍\u{FE0F}").normalized == AnnotationKey(sent: "👍").normalized   // true
/// ```
struct AnnotationKey: Sendable {
    /// The key exactly as the event carries it.
    let sent: String
    /// The grouping key: variation selectors removed, then NFC.
    let normalized: String

    /// Derives the grouping key of `sent`.
    init(sent: String) {
        self.sent = sent
        normalized = Self.normalize(sent)
    }

    /// A key read back from storage, where both forms are stored.
    init(sent: String, normalized: String) {
        self.sent = sent
        self.normalized = normalized
    }

    /// Removes variation selectors 1 to 256 (U+FE00 to U+FE0F, U+E0100 to U+E01EF), then composes to NFC.
    ///
    /// Selectors are removed first because they never take part in canonical composition, so removing them
    /// cannot leave a sequence that NFC would compose differently from a key typed without them.
    static func normalize(_ key: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: key.unicodeScalars.filter { !isVariationSelector($0) })
        return String(scalars).precomposedStringWithCanonicalMapping
    }

    /// Whether `scalar` is one of the 256 variation selectors.
    private static func isVariationSelector(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0xFE00...0xFE0F, 0xE0100...0xE01EF: true
        default: false
        }
    }
}

/// Byte equality of both forms.
extension AnnotationKey: Equatable {
    /// Equal when both forms have the same UTF-8 bytes.
    static func == (lhs: AnnotationKey, rhs: AnnotationKey) -> Bool {
        lhs.sent.utf8.elementsEqual(rhs.sent.utf8) && lhs.normalized.utf8.elementsEqual(rhs.normalized.utf8)
    }
}

/// A grouping key compared and hashed by its UTF-8 bytes, the identity of one `reaction_aggregate` row.
struct NormalizedKey: Sendable, Hashable, Comparable {
    /// The grouping key's bytes.
    let bytes: [UInt8]

    /// The grouping key of `text`, already normalised.
    init(_ text: String) {
        bytes = Array(text.utf8)
    }

    /// The key as text.
    var text: String { String(decoding: bytes, as: UTF8.self) }

    /// Byte order.
    static func < (lhs: NormalizedKey, rhs: NormalizedKey) -> Bool {
        lhs.bytes.lexicographicallyPrecedes(rhs.bytes)
    }
}

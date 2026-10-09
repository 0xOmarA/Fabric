package import FabricCore
package import FabricStore

/// A notification identifier of the account as the reconciler remembers it between passes (PN 1.8.3), held inline.
///
/// The reconciler keeps the pending first presents it has seen (`PendingSightings`), and during a large catch-up
/// those are tens of thousands. Kept as `NotificationIdentifier`, whose text is longer than Swift stores inline, each
/// was a heap string decoded by a pass and kept beside the ones every pass freed, which held the agent's malloc
/// regions dirty far above what it used (BB 9.1, BB-A22). A ledger identifier is canonical text of a store tag and
/// numbers (PN 1.7.10), so its key is those values in 24 bytes. Any other identifier keeps its text (`verbatim`).
///
/// The key is a function of the text and the text a function of the key, so two identifiers are equal exactly when
/// their keys are: a `ledger` key is made only from text that `identifier(under:)` writes back byte for byte
/// (lower-case hex, decimals without sign or leading zeros, the final `0`).
///
/// ```swift
/// let prefix = NotificationIdentifier.accountPrefix(account)
/// let key = PresentedKey(identifier, under: prefix)
/// let back = try key.identifier(under: prefix)   // == identifier
/// ```
package enum PresentedKey: Sendable, Hashable {
    /// A canonical ledger identifier under the account's prefix.
    case ledger(LedgerKey)
    /// Any other identifier, by its text.
    case verbatim(NotificationIdentifier)

    /// The key of `identifier`, read under `prefix` (`NotificationIdentifier.accountPrefix` of the reconciler's
    /// account); reading allocates nothing.
    package init(_ identifier: NotificationIdentifier, under prefix: String) {
        guard identifier.rawValue.utf8.starts(with: prefix.utf8),
            let key = LedgerKey(identifier.rawValue.utf8.dropFirst(prefix.utf8.count))
        else {
            self = .verbatim(identifier)
            return
        }
        self = .ledger(key)
    }

    /// The identifier the key stands for under `prefix`, the prefix it was read under.
    package func identifier(under prefix: String) throws(StoreFailure) -> NotificationIdentifier {
        switch self {
        case .ledger(let key):
            do {
                return try NotificationIdentifier(prefix + key.text)
            } catch {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a presented row's identifier was refused"))
            }
        case .verbatim(let identifier):
            return identifier
        }
    }
}

/// The values of a canonical ledger identifier after the account prefix: `<store tag>.<kind>.<a>.<b>.0`, where `a` is
/// a room nid (or an alert key's 64-bit digest) and `b` an event nid, epoch or generation (PN 1.7.10).
package struct LedgerKey: Sendable, Hashable {
    /// The store tag's 32 bits.
    let storeTag: UInt32
    /// The subject's kind.
    let kind: SubjectKind
    /// The first subject field.
    let first: UInt64
    /// The second subject field.
    let second: UInt64

    /// The key of `text`, absent when the text is not exactly what the ledger writes.
    init?(_ text: Substring.UTF8View) {
        var fields = IdentifierFields(text)
        guard let tagText = fields.next(), let kindText = fields.next(), let firstText = fields.next(), let secondText = fields.next(),
            let last = fields.next(), fields.isExhausted, last.elementsEqual("0".utf8), kindText.count == 1, let letter = kindText.first,
            let kind = SubjectKind(rawValue: letter), let storeTag = CanonicalText.hex(tagText, digits: 8),
            let second = CanonicalText.decimal(secondText)
        else {
            return nil
        }
        let first: UInt64?
        switch kind.firstField {
        case .decimal: first = CanonicalText.decimal(firstText)
        case .hexDigest: first = CanonicalText.hex(firstText, digits: 16)
        }
        guard let first else {
            return nil
        }
        self.storeTag = UInt32(truncatingIfNeeded: storeTag)
        self.kind = kind
        self.first = first
        self.second = second
    }

    /// The text after the account prefix, as the ledger writes it.
    var text: String {
        let firstText: String
        switch kind.firstField {
        case .decimal: firstText = String(first)
        case .hexDigest: firstText = CanonicalText.hexText(first, digits: 16)
        }
        return "\(CanonicalText.hexText(UInt64(storeTag), digits: 8)).\(String(UnicodeScalar(kind.rawValue))).\(firstText).\(second).0"
    }
}

/// The kind letter of a ledger identifier's subject (PN 1.7.10).
package enum SubjectKind: UInt8, Sendable, Hashable {
    /// A room event's individual notification.
    case event = 0x65
    /// An invite.
    case invite = 0x69
    /// A ring.
    case ring = 0x63
    /// A missed call.
    case missedCall = 0x6B
    /// A room summary.
    case summary = 0x73
    /// A verification request alert.
    case verificationRequest = 0x76
    /// A response-not-sent alert.
    case responseNotSent = 0x72
    /// A quarantined-activity alert.
    case quarantinedActivity = 0x71

    /// How the kind spells its first field.
    var firstField: FirstField {
        switch self {
        case .event, .invite, .ring, .missedCall, .summary: .decimal
        case .verificationRequest, .responseNotSent, .quarantinedActivity: .hexDigest
        }
    }
}

/// How a subject's first field is spelled.
enum FirstField: Sendable {
    /// A room nid in decimal.
    case decimal
    /// An alert key's digest in sixteen lower-case hex digits.
    case hexDigest
}

/// The dot-separated fields of an identifier's text, read without copying it.
private struct IdentifierFields {
    /// What is left to read.
    private var rest: Substring.UTF8View
    /// Whether the last field was read.
    private var ended = false

    /// The fields of `text`.
    init(_ text: Substring.UTF8View) {
        rest = text
    }

    /// Whether every field was read.
    var isExhausted: Bool {
        ended
    }

    /// The next field, absent after the last one.
    mutating func next() -> Substring.UTF8View? {
        guard !ended else {
            return nil
        }
        guard let dot = rest.firstIndex(of: UInt8(ascii: ".")) else {
            ended = true
            return rest
        }
        let field = rest[rest.startIndex..<dot]
        rest = rest[rest.index(after: dot)...]
        return field
    }
}

/// The canonical spellings the ledger writes into identifiers.
private enum CanonicalText {
    /// The value of a decimal without sign or leading zeros that fits `Int64`, as `\(value)` writes it.
    static func decimal(_ text: Substring.UTF8View) -> UInt64? {
        guard let first = text.first, text.count <= 19, first != UInt8(ascii: "0") || text.count == 1 else {
            return nil
        }
        var value: UInt64 = 0
        for byte in text {
            guard (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) else {
                return nil
            }
            let shifted = value.multipliedReportingOverflow(by: 10)
            let sum = shifted.partialValue.addingReportingOverflow(UInt64(byte - UInt8(ascii: "0")))
            guard !shifted.overflow, !sum.overflow, sum.partialValue <= UInt64(Int64.max) else {
                return nil
            }
            value = sum.partialValue
        }
        return value
    }

    /// The value of exactly `digits` lower-case hex digits.
    static func hex(_ text: Substring.UTF8View, digits: Int) -> UInt64? {
        guard text.count == digits else {
            return nil
        }
        var value: UInt64 = 0
        for byte in text {
            let digit: UInt8
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = byte - UInt8(ascii: "0")
            case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = byte - UInt8(ascii: "a") + 10
            default: return nil
            }
            value = value << 4 | UInt64(digit)
        }
        return value
    }

    /// `value` in exactly `digits` lower-case hex digits.
    static func hexText(_ value: UInt64, digits: Int) -> String {
        let text = String(value, radix: 16)
        return String(repeating: "0", count: max(digits - text.utf8.count, 0)) + text
    }
}

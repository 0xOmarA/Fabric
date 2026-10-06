package import FabricCore
internal import FabricCrypto
package import FabricJSON
package import FabricStore

/// A stable, collision-free identifier of one notification subject, handed to UserNotifications as is
/// (PN 1.7.10).
///
/// Format `fab1.<AccountKey>.<store tag>.<kind>.<subject>`. Room events (individual notifications and their
/// placeholders, which share an identifier so a late key updates in place), invites, rings and missed calls use
/// `<room nid>.<subject>`; summaries use `<room nid>.<generation>`; alerts use the first 16 hex digits of
/// SHA-256 of their alert key, then `.<generation>`. Nids are the store's interned integers and alert keys are
/// digested, so no Matrix identifier reaches the OS notification database; the store tag keeps a recreated
/// store's reused nids from ever matching an old notification. Health notices use the separate prefix `fab1.h.`.
///
/// ```swift
/// let id = NotificationIdentifier(account: key, storeTag: tag, subject: .event(room: room, event: event))
/// let prefix = NotificationIdentifier.accountPrefix(key)   // "fab1.<key>."
/// ```
package struct NotificationIdentifier: Sendable, Hashable, JSONCodable {
    /// The encoded identifier.
    package let rawValue: String

    /// The identifier of `subject` in `account`'s store tagged `storeTag`.
    package init(account: AccountKey, storeTag: StoreTag, subject: NotificationSubject) {
        rawValue = "\(Self.accountPrefix(account))\(storeTag.rawValue).\(subject.encoded)"
    }

    /// Validates an encoded identifier.
    package init(_ rawValue: String) throws(NotificationIdentifierError) {
        _ = try Self.parse(rawValue)
        self.rawValue = rawValue
    }

    /// Decodes an identifier from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        let text = try json.string()
        do {
            try self.init(text)
        } catch {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "notify.identifier")))
        }
    }

    /// The account prefix `fab1.<AccountKey>.` that one account's reconciler owns.
    package static func accountPrefix(_ account: AccountKey) -> String {
        "fab1.\(account.rawValue)."
    }

    /// The prefix of health notices, which belong to no account (PN 1.10.3).
    package static let healthPrefix = "fab1.h."

    /// The account, store tag and subject the identifier names.
    package var parts: NotificationIdentifierParts {
        get throws(NotificationIdentifierError) {
            try Self.parse(rawValue)
        }
    }

    /// The JSON string.
    package func jsonValue() -> JSONValue {
        .string(rawValue)
    }

    /// Parses an encoded identifier into its parts.
    private static func parse(_ text: String) throws(NotificationIdentifierError) -> NotificationIdentifierParts {
        let fields = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 7, fields[0] == "fab1" else {
            throw .malformed
        }
        let account: AccountKey
        do {
            account = try AccountKey(fields[1])
        } catch {
            throw .malformed
        }
        let tag = try StoreTag(fields[2])
        let subject = try NotificationSubject(kind: fields[3], first: fields[4], second: fields[5], rest: fields[6])
        return NotificationIdentifierParts(account: account, storeTag: tag, subject: subject)
    }
}

/// What a notification identifier names.
package enum NotificationSubject: Sendable, Hashable {
    /// A room event's individual notification or its placeholder.
    case event(room: RoomNid, event: EventNid)
    /// An invite: the room's membership epoch of the invite.
    case invite(room: RoomNid, membershipEpoch: Int64)
    /// A ring or call-waiting alert of the call whose invite is `invite`.
    case ring(room: RoomNid, invite: EventNid)
    /// The missed call after a ring of `invite`.
    case missedCall(room: RoomNid, invite: EventNid)
    /// A room's summary generation.
    case summary(room: RoomNid, generation: Int64)
    /// An alert generation of the alert with this key digest.
    case alert(AlertKind, digest: AlertKeyDigest, generation: Int64)

    /// The `<kind>.<a>.<b>.<c>` tail of the identifier; the last field is `0` where a kind has two fields only,
    /// so every identifier has the same number of fields.
    var encoded: String {
        switch self {
        case .event(let room, let event): "e.\(room.value).\(event.value).0"
        case .invite(let room, let epoch): "i.\(room.value).\(epoch).0"
        case .ring(let room, let invite): "c.\(room.value).\(invite.value).0"
        case .missedCall(let room, let invite): "k.\(room.value).\(invite.value).0"
        case .summary(let room, let generation): "s.\(room.value).\(generation).0"
        case .alert(let kind, let digest, let generation): "\(Self.letter(of: kind)).\(digest.hex).\(generation).0"
        }
    }

    /// Decodes the tail fields.
    init(kind: String, first: String, second: String, rest: String) throws(NotificationIdentifierError) {
        guard rest == "0", let secondValue = Int64(second), secondValue >= 0 else {
            throw .malformed
        }
        switch kind {
        case "v", "r", "q":
            let alertKind: AlertKind = kind == "v" ? .verificationRequest : kind == "r" ? .responseNotSent : .quarantinedActivity
            self = .alert(alertKind, digest: try AlertKeyDigest(hex: first), generation: secondValue)
            return
        default:
            break
        }
        guard let firstValue = Int64(first), let room = try? RoomNid(firstValue) else {
            throw .malformed
        }
        switch kind {
        case "e": self = .event(room: room, event: try Self.event(secondValue))
        case "i": self = .invite(room: room, membershipEpoch: secondValue)
        case "c": self = .ring(room: room, invite: try Self.event(secondValue))
        case "k": self = .missedCall(room: room, invite: try Self.event(secondValue))
        case "s": self = .summary(room: room, generation: secondValue)
        default: throw .malformed
        }
    }

    /// An event nid from its value.
    private static func event(_ value: Int64) throws(NotificationIdentifierError) -> EventNid {
        do {
            return try EventNid(value)
        } catch {
            throw .malformed
        }
    }

    /// The kind letter of an alert.
    private static func letter(of kind: AlertKind) -> String {
        switch kind {
        case .verificationRequest: "v"
        case .responseNotSent: "r"
        case .quarantinedActivity: "q"
        }
    }
}

/// The parsed parts of an identifier.
package struct NotificationIdentifierParts: Sendable, Hashable {
    /// The account.
    package let account: AccountKey
    /// The store tag.
    package let storeTag: StoreTag
    /// The subject.
    package let subject: NotificationSubject
}

/// The first 8 hex digits of `store_meta.store_id` (`notify_state.store_tag`), in every identifier.
package struct StoreTag: Sendable, Hashable {
    /// Eight lower-case hex digits.
    package let rawValue: String

    /// Validates eight lower-case hex digits.
    package init(_ rawValue: String) throws(NotificationIdentifierError) {
        guard rawValue.utf8.count == 8, rawValue.utf8.allSatisfy(Self.isLowerHex) else {
            throw .malformed
        }
        self.rawValue = rawValue
    }

    /// The tag of a store whose `store_id` bytes are `storeID`.
    package init(storeID: [UInt8]) {
        rawValue = String(HexDigits.lower(Array(storeID.prefix(4))))
    }

    /// Whether a byte is a lower-case hex digit.
    private static func isLowerHex(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
    }
}

/// The first 16 hex digits of SHA-256 of an alert key, which is what identifiers carry instead of the key.
package struct AlertKeyDigest: Sendable, Hashable {
    /// Sixteen lower-case hex digits.
    package let hex: String

    /// The digest of `key`'s bytes.
    package init(of key: AlertKey) {
        hex = String(HexDigits.lower(Array(SHA256Digest.hash(key.bytes).prefix(8))))
    }

    /// Validates sixteen lower-case hex digits.
    init(hex: String) throws(NotificationIdentifierError) {
        guard hex.utf8.count == 16, (try? StoreTag(String(hex.prefix(8)))) != nil, (try? StoreTag(String(hex.suffix(8)))) != nil else {
            throw .malformed
        }
        self.hex = hex
    }
}

/// Lower-case hexadecimal text.
enum HexDigits {
    /// The digits of `bytes`.
    static func lower(_ bytes: [UInt8]) -> String {
        let digits = Array("0123456789abcdef".utf8)
        return String(decoding: bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] }, as: UTF8.self)
    }
}

/// Why an identifier did not parse.
package enum NotificationIdentifierError: Error, Sendable, Equatable {
    /// Not a `fab1` account identifier of a known kind.
    case malformed
}

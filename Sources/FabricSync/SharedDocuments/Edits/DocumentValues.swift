package import FabricJSON

/// A secret-storage key's identifier, the `<id>` of `m.secret_storage.key.<id>` and a key of a secret's
/// `encrypted` map (spec `secrets.md`).
///
/// Validated once, so a patch can never name an empty key ID, which would address the description document
/// `m.secret_storage.key.` and an `encrypted` entry no client can open.
///
/// ```swift
/// let id = try SecretStorageKeyID("Kr3fZqU8")
/// ```
package struct SecretStorageKeyID: Sendable, Hashable, Comparable, JSONCodable {
    /// The key ID text.
    package let rawValue: String

    /// Validates a key ID: non-empty, without NUL.
    package init(_ rawValue: String) throws(DocumentValueError) {
        guard !rawValue.isEmpty, !rawValue.utf8.contains(0) else {
            throw .emptyOrNul(.secretStorageKeyID)
        }
        self.rawValue = rawValue
    }

    /// Decodes a key ID from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try DocumentValueDecoding.decode(json) { text throws(DocumentValueError) in try SecretStorageKeyID(text) }
    }

    /// The key ID as a JSON string.
    package func jsonValue() -> JSONValue { .string(rawValue) }

    /// Orders by bytes, so sets of key IDs encode in one order.
    package static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue.utf8.lexicographicallyPrecedes(rhs.rawValue.utf8)
    }

    /// The object key the ID is stored under in an `encrypted` map.
    var objectKey: JSONKey { JSONKey(rawValue) }
}

/// The store identity a rollback marker names (`app.fabric.rollback_marker.<device_id>`'s `store_id`, EI 1.7),
/// in the encoding EI writes it with.
package struct MarkerStoreID: Sendable, Hashable, JSONCodable {
    /// The encoded store ID.
    package let rawValue: String

    /// Validates an encoded store ID: non-empty, without NUL.
    package init(_ rawValue: String) throws(DocumentValueError) {
        guard !rawValue.isEmpty, !rawValue.utf8.contains(0) else {
            throw .emptyOrNul(.markerStoreID)
        }
        self.rawValue = rawValue
    }

    /// Decodes a store ID from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try DocumentValueDecoding.decode(json) { text throws(DocumentValueError) in try MarkerStoreID(text) }
    }

    /// The store ID as a JSON string.
    package func jsonValue() -> JSONValue { .string(rawValue) }
}

/// One emoji as `m.recent_emoji` stores it: any non-empty string (spec `recent_emoji.md` keeps entries whose
/// emoji a client does not recognise).
package struct RecentEmoji: Sendable, Hashable, JSONCodable {
    /// The emoji text.
    package let rawValue: String

    /// Validates an emoji string: non-empty, without NUL.
    package init(_ rawValue: String) throws(DocumentValueError) {
        guard !rawValue.isEmpty, !rawValue.utf8.contains(0) else {
            throw .emptyOrNul(.recentEmoji)
        }
        self.rawValue = rawValue
    }

    /// Decodes an emoji from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try DocumentValueDecoding.decode(json) { text throws(DocumentValueError) in try RecentEmoji(text) }
    }

    /// The emoji as a JSON string.
    package func jsonValue() -> JSONValue { .string(rawValue) }
}

/// A room's position under a tag: a number from 0 to 1 (spec `tags.md`), kept as its exact text so a
/// read-back compares byte for byte with what was written.
package struct TagOrder: Sendable, Hashable, JSONCodable {
    /// The number.
    package let number: JSONNumber

    /// Validates a number from 0 to 1.
    package init(_ number: JSONNumber) throws(DocumentValueError) {
        let value = number.double()
        guard value.isFinite, value >= 0, value <= 1 else {
            throw .outOfRange(.tagOrder)
        }
        self.number = number
    }

    /// Decodes an order from a JSON number.
    package init(json: JSONView) throws(JSONDecodingError) {
        let number = try json.number()
        self = try DocumentValueDecoding.decode(json) { _ throws(DocumentValueError) in try TagOrder(number) }
    }

    /// The order as a JSON number.
    package func jsonValue() -> JSONValue { .number(number) }
}

/// A server-name pattern of `m.room.server_acl`'s `allow` and `deny` lists (spec `server_acls.md`): any
/// non-empty glob, compared by exact string.
package struct ACLPattern: Sendable, Hashable, JSONCodable {
    /// The pattern text.
    package let rawValue: String

    /// Validates a pattern: non-empty, without NUL.
    package init(_ rawValue: String) throws(DocumentValueError) {
        guard !rawValue.isEmpty, !rawValue.utf8.contains(0) else {
            throw .emptyOrNul(.aclPattern)
        }
        self.rawValue = rawValue
    }

    /// Decodes a pattern from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try DocumentValueDecoding.decode(json) { text throws(DocumentValueError) in try ACLPattern(text) }
    }

    /// The pattern as a JSON string.
    package func jsonValue() -> JSONValue { .string(rawValue) }
}

/// A power level Fabric writes: an integer within the canonical JSON range, ±(2^53 − 1) (spec
/// `m.room.power_levels`), always written as a JSON integer, which every room version accepts (DC 13.3).
package struct PowerLevel: Sendable, Hashable, JSONCodable {
    /// The largest magnitude.
    static let magnitudeLimit: Int64 = 9_007_199_254_740_991

    /// The level.
    package let value: Int64

    /// Validates a level within the canonical range.
    package init(_ value: Int64) throws(DocumentValueError) {
        guard value >= -Self.magnitudeLimit, value <= Self.magnitudeLimit else {
            throw .outOfRange(.powerLevel)
        }
        self.value = value
    }

    /// Decodes a level from a JSON integer.
    package init(json: JSONView) throws(JSONDecodingError) {
        let value = try json.int64()
        self = try DocumentValueDecoding.decode(json) { _ throws(DocumentValueError) in try PowerLevel(value) }
    }

    /// The level as a JSON integer.
    package func jsonValue() -> JSONValue { .number(JSONNumber(value)) }
}

/// A key of `m.room.power_levels`' `notifications` map (`room`, or one a later spec adds).
package struct NotificationPowerKey: Sendable, Hashable, JSONCodable {
    /// The `room` key, whose level the spec defaults to 50.
    package static let room = NotificationPowerKey(validated: "room")

    /// The key text.
    package let rawValue: String

    /// Validates a key: non-empty, without NUL.
    package init(_ rawValue: String) throws(DocumentValueError) {
        guard !rawValue.isEmpty, !rawValue.utf8.contains(0) else {
            throw .emptyOrNul(.notificationPowerKey)
        }
        self.rawValue = rawValue
    }

    /// Decodes a key from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try DocumentValueDecoding.decode(json) { text throws(DocumentValueError) in try NotificationPowerKey(text) }
    }

    /// Wraps a constant known to be valid.
    private init(validated rawValue: String) {
        self.rawValue = rawValue
    }

    /// The key as a JSON string.
    package func jsonValue() -> JSONValue { .string(rawValue) }
}

/// The validated values and patches of shared-document edits, named in their refusals.
package enum DocumentValueKind: String, Sendable, Hashable {
    /// `SecretStorageKeyID`.
    case secretStorageKeyID
    /// `MarkerStoreID`.
    case markerStoreID
    /// `RecentEmoji`.
    case recentEmoji
    /// `TagOrder`.
    case tagOrder
    /// `ACLPattern`.
    case aclPattern
    /// `PowerLevel`.
    case powerLevel
    /// `SpaceChildFields.order`.
    case spaceChildOrder
    /// `NotificationPowerKey`.
    case notificationPowerKey
    /// `SecretPatch`.
    case secretPatch
    /// `SpaceChildFields.via`.
    case spaceChildVia
    /// `SpaceParentFields.via`.
    case spaceParentVia
    /// `MarkerWatermark`.
    case markerWatermark
}

/// Decoding of the validated values from JSON strings.
enum DocumentValueDecoding {
    /// Reads the string at `json` (or, for number-backed values, ignores it) and validates it with `make`,
    /// reporting a refusal as a constraint violation named after the value.
    static func decode<Value>(
        _ json: JSONView, _ make: (String) throws(DocumentValueError) -> Value
    ) throws(JSONDecodingError) -> Value {
        let text: String =
            switch json.kind {
            case .string: try json.string()
            case .null, .boolean, .number, .array, .object: ""
            }
        do {
            return try make(text)
        } catch {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "sync.sharedDocument.\(error.valueName)")))
        }
    }
}

/// Why a value of a shared-document patch was refused.
package enum DocumentValueError: Error, Sendable, Equatable {
    /// The text is empty or contains NUL.
    case emptyOrNul(DocumentValueKind)
    /// The value is outside its allowed range.
    case outOfRange(DocumentValueKind)
    /// A patch combines operations that contradict each other.
    case contradictory(DocumentValueKind)

    /// The name of the refused value, used as the rule name of a decoding failure.
    var valueName: String {
        switch self {
        case .emptyOrNul(let kind), .outOfRange(let kind), .contradictory(let kind): kind.rawValue
        }
    }
}

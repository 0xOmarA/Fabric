package import FabricJSON

/// One push condition as the spec defines it on the wire (spec `push_condition.yaml`, `push.md`
/// "Conditions").
///
/// This is the data model shared by FabricAPI (push rule endpoints), FabricSync (the shared-document editor)
/// and FabricPush, which turns it into its evaluator model (dotted paths parsed, globs compiled; PN 1.6.1).
/// Conditions decode per item as `Decoded<PushConditionDefinition>`: an unknown `kind` is
/// `Decoded.unrecognized` (it never matches), a known kind with bad parameters is `Decoded.malformed` (its
/// rule is skipped), and both keep their exact bytes so the rule re-encodes unchanged.
package enum PushConditionDefinition: Sendable, Equatable {
    /// `event_match`: a glob `pattern` on the event property at the dotted path `key`.
    case eventMatch(key: String, pattern: String)
    /// `event_property_is`: the property at `key` equals `value` exactly.
    case eventPropertyIs(key: String, value: ScalarJSON)
    /// `event_property_contains`: the array at `key` contains `value` exactly.
    case eventPropertyContains(key: String, value: ScalarJSON)
    /// `contains_display_name` (deprecated, still evaluated for user rules).
    case containsDisplayName
    /// `room_member_count` with its `is` predicate.
    case roomMemberCount(MemberCountPredicate)
    /// `sender_notification_permission` for the notification key `key`.
    case senderNotificationPermission(key: String)
}

/// Conditions decode by `kind` and encode back to their object.
extension PushConditionDefinition: JSONCodable {
    /// Decodes a condition; an unknown kind throws `.unrecognized`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let kind = try json.decode(String.self, at: "kind")
        switch kind {
        case "event_match":
            self = .eventMatch(key: try json.decode(String.self, at: "key"), pattern: try json.decode(String.self, at: "pattern"))
        case "event_property_is":
            self = .eventPropertyIs(key: try json.decode(String.self, at: "key"), value: try json.decode(ScalarJSON.self, at: "value"))
        case "event_property_contains":
            self = .eventPropertyContains(
                key: try json.decode(String.self, at: "key"), value: try json.decode(ScalarJSON.self, at: "value"))
        case "contains_display_name":
            self = .containsDisplayName
        case "room_member_count":
            self = .roomMemberCount(try json.decode(MemberCountPredicate.self, at: "is"))
        case "sender_notification_permission":
            self = .senderNotificationPermission(key: try json.decode(String.self, at: "key"))
        default:
            throw JSONDecodingError(path: [.key("kind")], failure: .unrecognized)
        }
    }

    /// The condition object.
    package func jsonValue() -> JSONValue {
        switch self {
        case .eventMatch(let key, let pattern):
            ["kind": "event_match", "key": .string(key), "pattern": .string(pattern)]
        case .eventPropertyIs(let key, let value):
            ["kind": "event_property_is", "key": .string(key), "value": value.jsonValue()]
        case .eventPropertyContains(let key, let value):
            ["kind": "event_property_contains", "key": .string(key), "value": value.jsonValue()]
        case .containsDisplayName:
            ["kind": "contains_display_name"]
        case .roomMemberCount(let predicate):
            ["kind": "room_member_count", "is": predicate.jsonValue()]
        case .senderNotificationPermission(let key):
            ["kind": "sender_notification_permission", "key": .string(key)]
        }
    }
}

/// A canonical JSON scalar, the value type of `event_property_is` and `event_property_contains`: strings,
/// integers within ±(2^53 − 1), booleans and null; no floats (spec `push_condition.yaml`).
package enum ScalarJSON: Sendable, Hashable {
    /// A string, compared by bytes.
    case string(String)
    /// An integer within the canonical JSON range.
    case integer(Int64)
    /// `true` or `false`.
    case boolean(Bool)
    /// `null`.
    case null

    /// Byte equality for strings, value equality otherwise.
    package static func == (lhs: ScalarJSON, rhs: ScalarJSON) -> Bool {
        switch (lhs, rhs) {
        case (.string(let left), .string(let right)): left.utf8.elementsEqual(right.utf8)
        case (.integer(let left), .integer(let right)): left == right
        case (.boolean(let left), .boolean(let right)): left == right
        case (.null, .null): true
        case (.string, _), (.integer, _), (.boolean, _), (.null, _): false
        }
    }

    /// Hashes consistently with `==`.
    package func hash(into hasher: inout Hasher) {
        switch self {
        case .string(let value):
            hasher.combine(0)
            hasher.combine(value)
        case .integer(let value):
            hasher.combine(1)
            hasher.combine(value)
        case .boolean(let value):
            hasher.combine(2)
            hasher.combine(value)
        case .null:
            hasher.combine(3)
        }
    }
}

/// Scalars decode from and encode to their JSON value.
extension ScalarJSON: JSONCodable {
    /// Decodes a scalar; fractions, exponents, out-of-range integers and containers fail.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch json.kind {
        case .string:
            self = .string(try json.string())
        case .number:
            let value = try json.int64()
            guard value >= -PowerLevelValueRule.magnitudeLimit, value <= PowerLevelValueRule.magnitudeLimit else {
                throw JSONDecodingError(.numberOutOfRange(String(value)))
            }
            self = .integer(value)
        case .boolean:
            self = .boolean(try json.bool())
        case .null:
            self = .null
        case .array, .object:
            throw JSONDecodingError(.typeMismatch(expected: .string, found: json.kind))
        }
    }

    /// The scalar's JSON value.
    package func jsonValue() -> JSONValue {
        switch self {
        case .string(let value): .string(value)
        case .integer(let value): .number(JSONNumber(value))
        case .boolean(let value): .bool(value)
        case .null: .null
        }
    }
}

/// The `is` predicate of `room_member_count`: an optional comparison prefix (`==`, `<`, `>`, `<=`, `>=`)
/// and a decimal count; no prefix means `==` (spec `push_condition.yaml`).
package struct MemberCountPredicate: Sendable, Hashable {
    /// The comparison.
    package let comparison: MemberCountComparison
    /// The count compared against.
    package let count: Int64
    /// Whether `==` was written out or implied, so the predicate re-encodes as received.
    package let prefixForm: FlagForm

    /// Parses `is` text.
    package init(_ text: String) throws(JSONDecodingError) {
        let match = ComparisonPrefix.all.first { text.utf8.starts(with: $0.text.utf8) }
        let digits = text.utf8.dropFirst(match.map { $0.text.utf8.count } ?? 0)
        guard !digits.isEmpty, digits.count <= 18, digits.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }),
            let count = Int64(String(decoding: digits, as: UTF8.self))
        else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "pushCondition.roomMemberCount.is")))
        }
        comparison = match?.comparison ?? .equal
        self.count = count
        prefixForm = match == nil ? .omitted : .explicit
    }

    /// Whether `memberCount` satisfies the predicate.
    package func holds(for memberCount: Int64) -> Bool {
        switch comparison {
        case .equal: memberCount == count
        case .less: memberCount < count
        case .greater: memberCount > count
        case .lessOrEqual: memberCount <= count
        case .greaterOrEqual: memberCount >= count
        }
    }

    /// The `is` text.
    package var text: String {
        let prefix: String =
            switch (comparison, prefixForm) {
            case (.equal, .omitted): ""
            case (.equal, .explicit): "=="
            case (.less, _): "<"
            case (.greater, _): ">"
            case (.lessOrEqual, _): "<="
            case (.greaterOrEqual, _): ">="
            }
        return prefix + String(count)
    }
}

/// Predicates decode from and encode to their `is` string.
extension MemberCountPredicate: JSONCodable {
    /// Decodes an `is` string.
    package init(json: JSONView) throws(JSONDecodingError) {
        try self.init(try json.string())
    }

    /// The `is` string.
    package func jsonValue() -> JSONValue {
        .string(text)
    }
}

/// The comparison of a member count predicate.
package enum MemberCountComparison: Sendable, Hashable {
    /// `==` or no prefix.
    case equal
    /// `<`.
    case less
    /// `>`.
    case greater
    /// `<=`.
    case lessOrEqual
    /// `>=`.
    case greaterOrEqual
}

/// A written comparison prefix of a member count predicate.
struct ComparisonPrefix {
    /// The prefix text.
    let text: String
    /// The comparison it denotes.
    let comparison: MemberCountComparison

    /// Every prefix, two-character ones first so `<=` is not read as `<`.
    static let all = [
        ComparisonPrefix(text: "==", comparison: .equal), ComparisonPrefix(text: "<=", comparison: .lessOrEqual),
        ComparisonPrefix(text: ">=", comparison: .greaterOrEqual), ComparisonPrefix(text: "<", comparison: .less),
        ComparisonPrefix(text: ">", comparison: .greater),
    ]
}

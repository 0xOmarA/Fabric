package import FabricJSON

/// The redaction algorithm of the room version (spec `v1-redactions`, `v6-redactions`, the v8 text,
/// `v9-redactions`, `v11-redactions`; DC 8.7).
extension RoomVersionRules {
    /// The redacted form of `event`: the top-level keys the algorithm protects, with `content` stripped to the
    /// keys protected for the event's type. Everything else, `unsigned` included, is removed.
    ///
    /// The input is the event as received (client format, or a stored raw row); member order is kept and
    /// values are copied exactly, so the redacted form of a stored event is stable across builds. DC stores
    /// the result in place of the event's raw bytes and keeps `redacted_by` in its own column, so the
    /// result carries no `redacted_because`. A redacted event can be redacted again with no change.
    ///
    /// ```swift
    /// let redacted = try KnownRoomVersion.v11.rules.redact(event)
    /// let bytes = redacted.encoded()
    /// ```
    package func redact(_ event: JSONView) throws(RedactionError) -> JSONValue {
        let members: [JSONMember]
        do {
            members = try event.members()
        } catch {
            throw .notAnObject
        }
        guard let typeView = event["type"], let type = try? typeView.string() else {
            throw .missingType
        }
        var kept = JSONObject()
        for member in members where redaction.protectedTopLevelKeys.contains(member.key) {
            let value =
                member.key == "content"
                ? try redactedContent(member.value, type: type)
                : try Self.materialise(member.value, at: member.key)
            kept[member.key] = value
        }
        return .object(kept)
    }

    /// `content` reduced to the keys the algorithm protects for events of `type`.
    private func redactedContent(_ content: JSONView, type: String) throws(RedactionError) -> JSONValue {
        let members: [JSONMember]
        do {
            members = try content.members()
        } catch {
            throw .contentNotAnObject
        }
        let rule = redaction.contentRule(for: type)
        var kept = JSONObject()
        for member in members {
            switch rule.treatment(of: member.key) {
            case .removed:
                continue
            case .kept:
                kept[member.key] = try Self.materialise(member.value, at: "content")
            case .keptWithOnly(let nestedKeys):
                guard let nested = try? member.value.members() else {
                    continue
                }
                var inner = JSONObject()
                for entry in nested where nestedKeys.contains(entry.key) {
                    inner[entry.key] = try Self.materialise(entry.value, at: "content")
                }
                kept[member.key] = .object(inner)
            }
        }
        return .object(kept)
    }

    /// Materialises a kept value, reporting a value too deep to materialise with the key it sits under.
    private static func materialise(_ view: JSONView, at key: JSONKey) throws(RedactionError) -> JSONValue {
        do {
            return try view.value()
        } catch {
            throw .unreadable(error.prefixed(with: .key(key)))
        }
    }
}

/// The key tables of each algorithm.
extension RedactionAlgorithm {
    /// Top-level keys that survive redaction.
    var protectedTopLevelKeys: Set<JSONKey> {
        let common: Set<JSONKey> = [
            "event_id", "type", "room_id", "sender", "state_key", "content", "hashes", "signatures", "depth",
            "prev_events", "auth_events", "origin_server_ts",
        ]
        switch self {
        case .v1, .v6, .v8, .v9: return common.union(["prev_state", "origin", "membership"])
        case .v11: return common
        }
    }

    /// How `content` of an event of `type` is stripped.
    func contentRule(for type: String) -> RedactedContentRule {
        switch type {
        case "m.room.member":
            switch self {
            case .v1, .v6, .v8: return .keeping(["membership"])
            case .v9: return .keeping(["membership", "join_authorised_via_users_server"])
            case .v11:
                return RedactedContentRule(
                    keptKeys: ["membership", "join_authorised_via_users_server"],
                    nestedKeys: ["third_party_invite": ["signed"]])
            }
        case "m.room.create":
            switch self {
            case .v1, .v6, .v8, .v9: return .keeping(["creator"])
            case .v11: return .keepingEverything
            }
        case "m.room.join_rules":
            switch self {
            case .v1, .v6: return .keeping(["join_rule"])
            case .v8, .v9, .v11: return .keeping(["join_rule", "allow"])
            }
        case "m.room.power_levels":
            let keys: Set<JSONKey> = ["ban", "events", "events_default", "kick", "redact", "state_default", "users", "users_default"]
            switch self {
            case .v1, .v6, .v8, .v9: return .keeping(keys)
            case .v11: return .keeping(keys.union(["invite"]))
            }
        case "m.room.aliases":
            switch self {
            case .v1: return .keeping(["aliases"])
            case .v6, .v8, .v9, .v11: return .keeping([])
            }
        case "m.room.history_visibility":
            return .keeping(["history_visibility"])
        case "m.room.redaction":
            switch self {
            case .v1, .v6, .v8, .v9: return .keeping([])
            case .v11: return .keeping(["redacts"])
            }
        default:
            return .keeping([])
        }
    }
}

/// Which content keys of one event type survive redaction.
struct RedactedContentRule {
    /// Keys kept with their whole value.
    let keptKeys: KeptContentKeys
    /// Keys kept as objects reduced to the listed inner keys (v11 `third_party_invite.signed`).
    let nestedKeys: [JSONKey: Set<JSONKey>]

    /// A rule keeping exactly `keys`.
    static func keeping(_ keys: Set<JSONKey>) -> RedactedContentRule {
        RedactedContentRule(keptKeys: .listed(keys), nestedKeys: [:])
    }

    /// A rule keeping every key (v11 `m.room.create`).
    static let keepingEverything = RedactedContentRule(keptKeys: .all, nestedKeys: [:])

    /// A rule keeping `keys` whole and `nestedKeys` reduced.
    init(keptKeys: Set<JSONKey>, nestedKeys: [JSONKey: Set<JSONKey>]) {
        self.init(keptKeys: .listed(keptKeys), nestedKeys: nestedKeys)
    }

    /// A rule from its parts.
    private init(keptKeys: KeptContentKeys, nestedKeys: [JSONKey: Set<JSONKey>]) {
        self.keptKeys = keptKeys
        self.nestedKeys = nestedKeys
    }

    /// What happens to the content member `key`.
    func treatment(of key: JSONKey) -> ContentKeyTreatment {
        if let nested = nestedKeys[key] {
            return .keptWithOnly(nested)
        }
        switch keptKeys {
        case .all: return .kept
        case .listed(let keys): return keys.contains(key) ? .kept : .removed
        }
    }
}

/// The whole-value keys of a content rule.
enum KeptContentKeys {
    /// Every key survives.
    case all
    /// Only these keys survive.
    case listed(Set<JSONKey>)
}

/// What redaction does to one content member.
enum ContentKeyTreatment {
    /// Removed.
    case removed
    /// Kept with its whole value.
    case kept
    /// Kept as an object holding only these keys; a non-object value is removed.
    case keptWithOnly(Set<JSONKey>)
}

/// Why an event could not be redacted.
package enum RedactionError: Error, Sendable, Equatable {
    /// The event is not a JSON object.
    case notAnObject
    /// The event has no string `type`, so the content rule cannot be chosen.
    case missingType
    /// `content` is present but not an object.
    case contentNotAnObject
    /// A kept value could not be materialised (nested deeper than `JSONValue.maximumDepth`).
    case unreadable(JSONDecodingError)
}

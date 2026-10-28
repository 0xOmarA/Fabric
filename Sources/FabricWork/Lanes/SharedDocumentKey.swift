package import FabricCore
package import FabricJSON

/// A server document edited by whole-value writes, serialised by its own lane (`LaneKey.sharedDocument`,
/// DC 13.1) and named by `ParkReason.documentNeedsAttention`.
///
/// Declared in FabricWork because the frozen lane and park types carry it and FabricWork sits below
/// FabricProtocol's push-rule model; the push-rule case therefore carries FabricWork's own `RuleKind` and
/// `RuleID`, which DC converts from its push-rule types.
package enum SharedDocumentKey: Sendable, Hashable, JSONCodable {
    /// Global account data of one type (m.direct, m.ignored_user_list, m.recent_emoji, ...).
    case globalAccountData(EventType)
    /// Room account data of one type (m.marked_unread; m.fully_read is a marker, not a document).
    case roomAccountData(RoomId, EventType)
    /// One state event (m.room.power_levels, m.room.pinned_events, m.room.server_acl, m.space.child, ...).
    case state(RoomId, EventType, StateKey)
    /// One push rule (per-rule endpoints).
    case pushRule(RuleKind, RuleID)
    /// One room tag set (per-tag endpoints, serialised per room).
    case roomTags(RoomId)

    /// The JSON array form, used inside stored lane keys and park reasons.
    package func jsonValue() -> JSONValue {
        switch self {
        case .globalAccountData(let type):
            ["globalAccountData", type.jsonValue()]
        case .roomAccountData(let room, let type):
            ["roomAccountData", room.jsonValue(), type.jsonValue()]
        case .state(let room, let type, let stateKey):
            ["state", room.jsonValue(), type.jsonValue(), stateKey.jsonValue()]
        case .pushRule(let kind, let rule):
            ["pushRule", .string(kind.rawValue), .string(rule.rawValue)]
        case .roomTags(let room):
            ["roomTags", room.jsonValue()]
        }
    }

    /// Decodes the JSON array form.
    package init(json: JSONView) throws(JSONDecodingError) {
        let parts = try json.elements()
        guard let head = parts.first else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "work.sharedDocument.empty")))
        }
        let rest = Array(parts.dropFirst())
        switch (try head.string(), rest.count) {
        case ("globalAccountData", 1):
            self = .globalAccountData(try EventType(json: rest[0]))
        case ("roomAccountData", 2):
            self = .roomAccountData(try RoomId(json: rest[0]), try EventType(json: rest[1]))
        case ("state", 3):
            self = .state(try RoomId(json: rest[0]), try EventType(json: rest[1]), try StateKey(json: rest[2]))
        case ("pushRule", 2):
            guard let kind = RuleKind(rawValue: try rest[0].string()) else {
                throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "work.sharedDocument.ruleKind")))
            }
            self = .pushRule(kind, RuleID(try rest[1].string()))
        case ("roomTags", 1):
            self = .roomTags(try RoomId(json: rest[0]))
        default:
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "work.sharedDocument.unknown")))
        }
    }

    /// The push-rule kinds of the spec's per-rule endpoints (`/pushrules/global/{kind}/{ruleId}`).
    package enum RuleKind: String, Sendable, Hashable, CaseIterable {
        /// `override`.
        case override
        /// `content`.
        case content
        /// `room`.
        case room
        /// `sender`.
        case sender
        /// `underride`.
        case underride
    }

    /// A push rule's identifier, kept verbatim (server-default rules start with `.`).
    package struct RuleID: Sendable, Hashable {
        /// The rule ID text.
        package let rawValue: String

        /// A rule ID.
        package init(_ rawValue: String) {
            self.rawValue = rawValue
        }

        /// Whether `text` may name a rule the user creates (`pushrules.yaml` setPushRule `ruleId`): not empty, not
        /// starting with a dot (reserved for server-default rules, which a server MUST refuse) and without `/` or `\`.
        package static func isUserDefinable(_ text: String) -> Bool {
            !text.isEmpty && !text.hasPrefix(".") && !text.contains("/") && !text.contains("\\")
        }
    }
}

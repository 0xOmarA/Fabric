package import FabricCore
package import FabricJSON
package import FabricProtocol
package import FabricStore

/// Who may join a room, as its `m.room.join_rules` states it (`_index.md` "Join rules"): read faithfully, never
/// collapsed to the closest rule a form happens to offer, so a restricted room is never shown or saved as invite-only.
///
/// ```swift
/// let rule = JoinAccessRule.restricted([space])    // join_rule restricted, allow [{type: m.room_membership, room_id: space}]
/// ```
package enum JoinAccessRule: Sendable, Hashable {
    /// `invite`: only invited people (also a room without the event, whose creator alone may join).
    case invite
    /// `public`: anyone.
    case publicRoom
    /// `knock`: anyone may ask; a member lets them in (room version 7 on).
    case knock
    /// `restricted`: members of the listed rooms may join without an invitation (room version 8 on).
    case restricted([RoomId])
    /// `knock_restricted`: as `restricted`, and anyone else may knock (room version 10 on).
    case knockRestricted([RoomId])
    /// A rule this build does not offer (`private`, or one a later spec adds), shown as written and never rewritten
    /// by a save that does not change it.
    case unrecognised(String)

    /// The kind of rule, which the room version decides is offered.
    package var kind: JoinRuleKind {
        switch self {
        case .invite: .invite
        case .publicRoom: .publicRoom
        case .knock: .knock
        case .restricted: .restricted
        case .knockRestricted: .knockRestricted
        case .unrecognised(let text): .unrecognised(text)
        }
    }

    /// The rooms whose members may join, for the two restricted rules; empty for every other rule.
    package var allowedRooms: [RoomId] {
        switch self {
        case .restricted(let rooms), .knockRestricted(let rooms): rooms
        case .invite, .publicRoom, .knock, .unrecognised: []
        }
    }
}

/// The kind of a join rule without its allow list: what the room version decides a form may offer (`rooms/_index.md`
/// feature matrix: knocking from version 7, `restricted` from 8, `knock_restricted` from 10).
package enum JoinRuleKind: Sendable, Hashable {
    /// `invite`, offered in every version.
    case invite
    /// `public`, offered in every version.
    case publicRoom
    /// `knock`.
    case knock
    /// `restricted`.
    case restricted
    /// `knock_restricted`.
    case knockRestricted
    /// A rule this build does not write; never offered, only kept.
    case unrecognised(String)

    /// The rules a room of `version` may be given, in the order a form lists them; a version this build does not know
    /// is offered only the rules every version has, since what else it allows cannot be told.
    package static func offered(in version: RoomVersion) -> [JoinRuleKind] {
        guard case .known(let known) = version else {
            return [.invite, .publicRoom]
        }
        let features = known.rules.features
        var kinds: [JoinRuleKind] = [.invite, .publicRoom]
        if features.contains(.knocking) {
            kinds.append(.knock)
        }
        if features.contains(.restrictedJoinRule) {
            kinds.append(.restricted)
        }
        if features.contains(.knockRestrictedJoinRule) {
            kinds.append(.knockRestricted)
        }
        return kinds
    }

    /// The wire name of the rule.
    var wireValue: String {
        switch self {
        case .invite: "invite"
        case .publicRoom: "public"
        case .knock: "knock"
        case .restricted: "restricted"
        case .knockRestricted: "knock_restricted"
        case .unrecognised(let text): text
        }
    }
}

/// A room's join rule with everything a rewrite must keep (W12.2, R052): the rule, the allow conditions of a type this
/// build does not model (kept verbatim so a rewrite never drops them), the event's other members, the room's version
/// and the rules that version lets a form offer.
///
/// ```swift
/// guard case .known(let access) = try RoomFacts(account: me).joinAccess(of: room, in: snapshot) else { return }
/// let command = try access.command(setting: .knockRestricted(access.rule.allowedRooms), in: room)
/// ```
package struct RoomJoinAccess: Sendable, Equatable {
    /// The rule in effect.
    package let rule: JoinAccessRule
    /// The `allow` entries that are not `m.room_membership` conditions with a room ID, as written.
    package let foreignConditions: [JSONValue]
    /// The members of the event besides `join_rule` and `allow`, as written.
    package let extensions: JSONObject
    /// The room's version, from its `m.room.create` (version 1 when it names none).
    package let version: RoomVersion

    /// An access from its parts.
    package init(rule: JoinAccessRule, foreignConditions: [JSONValue], extensions: JSONObject, version: RoomVersion) {
        self.rule = rule
        self.foreignConditions = foreignConditions
        self.extensions = extensions
        self.version = version
    }

    /// The rules a form may offer for this room: its version's (`JoinRuleKind.offered(in:)`). The rule in effect is
    /// shown as it is even when the list lacks it, and may be written again.
    package var offered: [JoinRuleKind] {
        JoinRuleKind.offered(in: version)
    }

    /// `m.room.join_rules`.
    static let eventType = "m.room.join_rules"

    /// The access a join rules content states, read leniently: a missing or non-string `join_rule` is a rule this build
    /// does not know (an empty name), never `invite`.
    static func decoded(_ view: JSONView, version: RoomVersion) -> RoomJoinAccess {
        guard let object = try? JSONObject(json: view) else {
            return RoomJoinAccess(rule: .unrecognised(""), foreignConditions: [], extensions: JSONObject(), version: version)
        }
        var rooms: [RoomId] = []
        var foreign: [JSONValue] = []
        if case .array(let entries)? = object["allow"] {
            for entry in entries {
                if let room = membershipRoom(entry) {
                    rooms.append(room)
                } else {
                    foreign.append(entry)
                }
            }
        }
        let name: String =
            switch object["join_rule"] {
            case .string(let text)?: text
            case .none, .null?, .bool?, .number?, .array?, .object?: ""
            }
        let rule: JoinAccessRule =
            switch name {
            case "invite": .invite
            case "public": .publicRoom
            case "knock": .knock
            case "restricted": .restricted(rooms)
            case "knock_restricted": .knockRestricted(rooms)
            default: .unrecognised(name)
            }
        let extensions = JSONObject(members: object.members.filter { $0.key != "join_rule" && $0.key != "allow" })
        return RoomJoinAccess(rule: rule, foreignConditions: foreign, extensions: extensions, version: version)
    }

    /// The room an `m.room_membership` condition names; nil for any other entry.
    private static func membershipRoom(_ entry: JSONValue) -> RoomId? {
        guard case .object(let condition) = entry, condition["type"] == .string("m.room_membership"), case .string(let text)? = condition["room_id"]
        else {
            return nil
        }
        return try? RoomId(text)
    }

    /// The `m.room.join_rules` content that makes the rule `rule`, keeping this event's other members: the two
    /// restricted rules carry `allow` (the membership conditions of `rule`'s rooms, then the foreign conditions as
    /// read), every other rule none. A rule the room's version does not offer is refused, unless it is the rule in
    /// effect, which may always be written again.
    package func content(setting rule: JoinAccessRule) throws(JoinRuleRefusal) -> JSONObject {
        guard offered.contains(rule.kind) || rule.kind == self.rule.kind else {
            throw .notSupportedByVersion(rule.kind, version)
        }
        var members = [JSONObject.Member(key: "join_rule", value: .string(rule.kind.wireValue))]
        switch rule {
        case .restricted(let rooms), .knockRestricted(let rooms):
            let conditions: [JSONValue] = rooms.map { .object(["type": "m.room_membership", "room_id": .string($0.rawValue)]) }
            members.append(JSONObject.Member(key: "allow", value: .array(conditions + foreignConditions)))
        case .invite, .publicRoom, .knock, .unrecognised:
            break
        }
        return JSONObject(members: members + extensions.members)
    }

    /// The state command that makes the room's rule `rule` (`content(setting:)`), on the room's lane.
    package func command(setting rule: JoinAccessRule, in room: RoomId) throws(JoinRuleRefusal) -> SetStateCommand {
        let content = try content(setting: rule)
        do {
            return SetStateCommand(room: room, eventType: try EventType(Self.eventType), stateKey: StateKey(""), content: content)
        } catch {
            throw .invalidType
        }
    }
}

extension RoomFacts {
    /// The join access of `room` in a snapshot (`RoomJoinAccess`). A room whose create event is not stored is unknown;
    /// a room without a join rules event is invite-only (only its creator may join, `rooms/v1.md` auth rules).
    package func joinAccess<Store: RoomStateQuerying & ~Copyable>(of room: RoomId, in store: borrowing Store) throws(StoreFailure)
        -> Knowledge<RoomJoinAccess>
    {
        let version: RoomVersion
        switch try roomVersion(of: room, in: store) {
        case .known(let known): version = known
        case .confirmedAbsent: return .unknown(.partialData)
        case .unknown(let reason): return .unknown(reason)
        case .unavailable(let reason): return .unavailable(reason)
        }
        switch try state(RoomJoinAccess.eventType, of: room, in: store) {
        case .content(let view):
            return .known(RoomJoinAccess.decoded(view, version: version))
        case .absent(.confirmed):
            return .known(RoomJoinAccess(rule: .invite, foreignConditions: [], extensions: JSONObject(), version: version))
        case .absent(.unknown(let reason)):
            return .unknown(reason)
        }
    }
}

/// Why a join rule was not written.
package enum JoinRuleRefusal: Error, Sendable, Equatable {
    /// The room's version does not have the rule (`rooms/_index.md` feature matrix); nothing was queued.
    case notSupportedByVersion(JoinRuleKind, RoomVersion)
    /// `m.room.join_rules` did not validate as an event type (never the case for the constant).
    case invalidType
}

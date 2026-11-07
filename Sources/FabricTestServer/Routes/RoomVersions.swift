import FabricJSON

/// A room version the model creates rooms of, and the rules of it the model's routes follow, as tuwunel 1.9.3 applies
/// them (`room_version.rs`, ruma's `RoomVersionRules`): which versions it serves, how a room ID looks, whether the
/// create event names its creator, whether creators stand above every power level, whether the room takes knocks, and
/// what the redaction algorithm keeps.
struct ModelRoomVersion: Hashable, Comparable {
    /// The version number: the model serves only the numbered versions of the spec.
    let number: Int

    /// The version a request names, if the model serves it: tuwunel's stable versions 6 to 12 and the unstable 3 to 5,
    /// which its default `allow_unstable_room_versions = true` admits; any other answers 400
    /// `M_UNSUPPORTED_ROOM_VERSION` (`ModelRefusal.unsupportedRoomVersion`).
    init?(requested text: String) {
        guard let number = Int(text), Self.served.contains(number), String(number) == text else {
            return nil
        }
        self.number = number
    }

    /// The version a room's `m.room.create` content names: version 1 when it names none, as the spec reads a create
    /// event without `room_version`, and as version 1 too when it names one the model does not serve (no model route
    /// writes such a room; `initial_state` could), so a room always has rules.
    init(createContent: JSONValue?) {
        let named = createContent?.field("room_version")?.textValue.flatMap(Int.init)
        number = named.flatMap { Self.served.contains($0) ? $0 : nil } ?? 1
    }

    /// A version by number.
    private init(number: Int) {
        self.number = number
    }

    /// Room version 12, tuwunel's default for a new room.
    static let v12 = ModelRoomVersion(number: 12)

    /// The numbers tuwunel 1.9.3 serves by default.
    private static let served = 3...12

    /// The version text, as `m.room.create` carries it.
    var text: String {
        String(number)
    }

    /// Whether a room ID names its server (`!opaque:server`): before version 12; from 12 on a room ID is the create
    /// event's hash and names none.
    var roomIdsNameTheServer: Bool {
        number < 12
    }

    /// Whether the create event names its creator in `creator`: up to version 10; from 11 on the creator is the create
    /// event's sender.
    var createNamesTheCreator: Bool {
        number <= 10
    }

    /// Whether the room's creators (the create event's sender and its `additional_creators`) stand above every power
    /// level and are listed in no power-level `users` map: from version 12 on.
    var privilegesCreators: Bool {
        number >= 12
    }

    /// Whether the room takes knocks (`knock` join rule, `knock` membership): from version 7 on.
    var takesKnocks: Bool {
        number >= 7
    }

    /// Whether the `knock_restricted` join rule takes knocks too: from version 10 on.
    var takesRestrictedKnocks: Bool {
        number >= 10
    }

    /// Orders by number.
    static func < (lhs: ModelRoomVersion, rhs: ModelRoomVersion) -> Bool {
        lhs.number < rhs.number
    }

    /// What the redaction algorithm keeps of an event of `type` with `content` in a room of this version (the spec's
    /// "Redactions" of each room version, as ruma's `redact_in_place` applies them): the listed content keys of the
    /// types the algorithm names, nothing of any other type.
    func redactedContent(of type: String, _ content: JSONValue) -> JSONValue {
        let kept: [String]
        switch type {
        case "m.room.member":
            kept = ["membership"] + (number >= 9 ? ["join_authorised_via_users_server"] : [])
            let signed = number >= 11 ? content.field("third_party_invite")?.field("signed") : nil
            let members = Self.keeping(kept, of: content) + (signed.map { [ModelMember("third_party_invite", .members([ModelMember("signed", $0)]))] } ?? [])
            return .members(members)
        case "m.room.create":
            guard number < 11 else {
                return content
            }
            kept = ["creator"]
        case "m.room.join_rules":
            kept = ["join_rule"] + (number >= 8 ? ["allow"] : [])
        case "m.room.power_levels":
            kept = ["ban", "events", "events_default"] + (number >= 11 ? ["invite"] : []) + [
                "kick", "redact", "state_default", "users", "users_default",
            ]
        case "m.room.history_visibility":
            kept = ["history_visibility"]
        case "m.room.redaction":
            kept = number >= 11 ? ["redacts"] : []
        case "m.room.aliases":
            kept = number <= 5 ? ["aliases"] : []
        default:
            kept = []
        }
        return .members(Self.keeping(kept, of: content))
    }

    /// The members of `content` named in `keys`, in `content`'s order.
    private static func keeping(_ keys: [String], of content: JSONValue) -> [ModelMember] {
        (content.objectMembers ?? []).filter { keys.contains($0.key.rawValue) }.map { ModelMember($0.key.rawValue, $0.value) }
    }
}

/// A user's power in a room: a level, or a creator's of a room that privileges its creators (version 12), which stands
/// above every level.
enum ModelPower: Comparable {
    /// A level from the power levels (`users`, else `users_default`).
    case level(Int64)
    /// A creator of a version 12 room.
    case creator
}

extension RoomRecord {
    /// The room's version, from its `m.room.create`.
    var version: ModelRoomVersion {
        ModelRoomVersion(createContent: content("m.room.create"))
    }

    /// The room's creators: the create event's sender (or, up to version 10, its `creator`) and, from version 12, its
    /// `additional_creators`.
    var creators: Set<String> {
        guard let index = state[StateKey(type: "m.room.create", key: "")] else {
            return []
        }
        let create = events[index]
        let creator = version.createNamesTheCreator ? create.content.field("creator")?.textValue ?? create.sender : create.sender
        let additional = version.privilegesCreators ? create.content.field("additional_creators")?.arrayElements?.compactMap(\.textValue) ?? [] : []
        return Set([creator] + additional)
    }

    /// `user`'s power, as the spec's authorization rules read it: a creator's of a version 12 room; else the power
    /// levels' `users` entry or `users_default` (0 when absent); in a room without power levels, 100 for a creator and 0
    /// for anyone else.
    func power(of user: String) -> ModelPower {
        if version.privilegesCreators, creators.contains(user) {
            return .creator
        }
        guard let levels = content("m.room.power_levels") else {
            return .level(creators.contains(user) ? 100 : 0)
        }
        return .level(levels.field("users")?.field(user)?.integerValue ?? levels.field("users_default")?.integerValue ?? 0)
    }

    /// The level a state event of `type` needs: its `events` entry, else `state_default` (50 when absent; 0 in a room
    /// without power levels).
    func level(forState type: String) -> Int64 {
        guard let levels = content("m.room.power_levels") else {
            return 0
        }
        return levels.field("events")?.field(type)?.integerValue ?? levels.field("state_default")?.integerValue ?? 50
    }

    /// The level a message event of `type` needs: its `events` entry, else `events_default` (0 when absent).
    func level(forMessage type: String) -> Int64 {
        let levels = content("m.room.power_levels")
        return levels?.field("events")?.field(type)?.integerValue ?? levels?.field("events_default")?.integerValue ?? 0
    }

    /// The level redacting another user's event needs: `redact` (50 when absent; 0 in a room without power levels).
    var redactLevel: Int64 {
        guard let levels = content("m.room.power_levels") else {
            return 0
        }
        return levels.field("redact")?.integerValue ?? 50
    }

    /// Whether `user`'s power reaches `level`.
    func user(_ user: String, reaches level: Int64) -> Bool {
        power(of: user) >= .level(level)
    }
}

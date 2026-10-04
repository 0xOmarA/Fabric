package import FabricCore
package import FabricJSON

/// An edit of `m.direct` (DC 13.3): one room added to or removed from one user's array, never a whole value.
package enum DirectPatch: Sendable, Hashable, JSONCodable {
    /// Lists `room` as a direct chat with `user`; a missing key becomes `[room]`.
    case add(UserId, RoomId)
    /// Removes `room` from `user`'s array; the key goes when its array empties.
    case remove(UserId, RoomId)

    /// Decodes `["add" | "remove", user, room]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "directPatch")
        switch (tagged.tag, tagged.parts.count) {
        case ("add", 2): self = .add(try UserId(json: tagged.parts[0]), try RoomId(json: tagged.parts[1]))
        case ("remove", 2): self = .remove(try UserId(json: tagged.parts[0]), try RoomId(json: tagged.parts[1]))
        default: throw tagged.unknown()
        }
    }

    /// Encodes `["add" | "remove", user, room]`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .add(let user, let room): ["add", user.jsonValue(), room.jsonValue()]
        case .remove(let user, let room): ["remove", user.jsonValue(), room.jsonValue()]
        }
    }
}

/// An edit of `m.ignored_user_list` (DC 13.3): one key of `ignored_users`.
package enum IgnorePatch: Sendable, Hashable, JSONCodable {
    /// Ignores `user`.
    case add(UserId)
    /// Stops ignoring `user`.
    case remove(UserId)

    /// Decodes `["add" | "remove", user]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "ignorePatch")
        switch (tagged.tag, tagged.parts.count) {
        case ("add", 1): self = .add(try UserId(json: tagged.parts[0]))
        case ("remove", 1): self = .remove(try UserId(json: tagged.parts[0]))
        default: throw tagged.unknown()
        }
    }

    /// Encodes `["add" | "remove", user]`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .add(let user): ["add", user.jsonValue()]
        case .remove(let user): ["remove", user.jsonValue()]
        }
    }
}

/// An edit of `m.recent_emoji` (spec `recent_emoji.md`, DC 13.3).
package enum RecentEmojiPatch: Sendable, Hashable, JSONCodable {
    /// The emoji was used once more: it moves to the front with its total incremented (or 1), and the array
    /// is cut to 100 entries from its end.
    case used(RecentEmoji)

    /// Decodes `["used", emoji]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "recentEmojiPatch")
        switch (tagged.tag, tagged.parts.count) {
        case ("used", 1): self = .used(try RecentEmoji(json: tagged.parts[0]))
        default: throw tagged.unknown()
        }
    }

    /// Encodes `["used", emoji]`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .used(let emoji): ["used", emoji.jsonValue()]
        }
    }
}

/// An edit of `m.invite_permission_config` (spec `invite_permission.md`, DC 13.3).
package enum InvitePermissionPatch: Sendable, Hashable, JSONCodable {
    /// Sets what happens to invites by default.
    case setDefaultAction(InviteDefaultAction)

    /// Decodes `["setDefaultAction", "block" | "allow"]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "invitePermissionPatch")
        switch (tagged.tag, tagged.parts.count) {
        case ("setDefaultAction", 1):
            guard let action = InviteDefaultAction(rawValue: try tagged.parts[0].string()) else {
                throw tagged.unknown()
            }
            self = .setDefaultAction(action)
        default:
            throw tagged.unknown()
        }
    }

    /// Encodes `["setDefaultAction", "block" | "allow"]`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .setDefaultAction(let action): ["setDefaultAction", .string(action.rawValue)]
        }
    }
}

/// The default handling of invites `m.invite_permission_config` states.
package enum InviteDefaultAction: String, Sendable, Hashable {
    /// `default_action: "block"`: every invite is rejected.
    case block
    /// No `default_action`: invites are allowed (the spec writes the event without the property).
    case allow
}

/// An edit of `m.image_pack.rooms` (spec `image_packs.md`, DC 13.3): one pack of one room.
package enum ImagePackRoomsPatch: Sendable, Hashable, JSONCodable {
    /// Enables the room's pack under `stateKey` globally (`rooms[room][stateKey] = {}`, an existing object
    /// kept).
    case enable(RoomId, StateKey)
    /// Disables it; the room's map goes when it empties.
    case disable(RoomId, StateKey)

    /// Decodes `["enable" | "disable", room, stateKey]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "imagePackRoomsPatch")
        switch (tagged.tag, tagged.parts.count) {
        case ("enable", 2): self = .enable(try RoomId(json: tagged.parts[0]), try StateKey(json: tagged.parts[1]))
        case ("disable", 2): self = .disable(try RoomId(json: tagged.parts[0]), try StateKey(json: tagged.parts[1]))
        default: throw tagged.unknown()
        }
    }

    /// Encodes `["enable" | "disable", room, stateKey]`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .enable(let room, let key): ["enable", room.jsonValue(), key.jsonValue()]
        case .disable(let room, let key): ["disable", room.jsonValue(), key.jsonValue()]
        }
    }
}

/// An edit of `m.key_backup` (EI 1.27, DC 13.3).
package enum KeyBackupPatch: Sendable, Hashable, JSONCodable {
    /// Writes `enabled` as a boolean.
    case set(BackupPreference)

    /// Decodes `["set", "enabled" | "disabled"]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "keyBackupPatch")
        switch (tagged.tag, tagged.parts.count) {
        case ("set", 1):
            guard let preference = BackupPreference(rawValue: try tagged.parts[0].string()) else {
                throw tagged.unknown()
            }
            self = .set(preference)
        default:
            throw tagged.unknown()
        }
    }

    /// Encodes `["set", "enabled" | "disabled"]`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .set(let preference): ["set", .string(preference.rawValue)]
        }
    }
}

/// Whether the user wants key backup, as `m.key_backup.enabled` states it.
package enum BackupPreference: String, Sendable, Hashable {
    /// `enabled: true`.
    case enabled
    /// `enabled: false`.
    case disabled

    /// The boolean written.
    var flag: Bool {
        switch self {
        case .enabled: true
        case .disabled: false
        }
    }
}

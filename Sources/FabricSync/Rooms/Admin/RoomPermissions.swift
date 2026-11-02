package import FabricCore
internal import FabricJSON
package import FabricProtocol
package import FabricStore

/// A room's permissions as Room Settings' Permissions section and the member menu's Role edit them (W12.2, W14.10;
/// R053; `_index.md` "Users can grant other users increased power levels up to their own power level", `rooms/v12.md`
/// auth rules 10.1 to 10.10): the per-action levels, the users with explicit levels, the room's version 12 creators and
/// the account's own power, read from one snapshot, and the edits of single levels.
///
/// Every edit is a `SharedDocumentEdit.powerLevels` (DC 13.3), so another admin's concurrent change survives it, with
/// the creators taken from the room's create event (`ElevatedCreators`: the sender and `additional_creators` where
/// the version raises them above every integer, none otherwise). Before an edit is handed out the levels it would make
/// are judged by `RoomCapabilities.powerLevelChange(to:)`, DC 9.7's mirror of rule 10: a grant above the account's own
/// power (the room's largest integer for a creator), a change to someone at or above it, a change to an action whose
/// current or new level is above it, and any level for a version 12 creator are refused, with nothing queued.
///
/// ```swift
/// guard case .known(let permissions) = try RoomPermissions.read(of: room, for: me, in: snapshot) else { return }
/// if case .edit(let edit) = permissions.setting(.user(bob), to: try PowerLevel(50)) { submit(edit) }
/// ```
package struct RoomPermissions: Sendable, Equatable {
    /// The largest level any room accepts (`PowerLevel`'s canonical range), the cap of a version 12 creator's grants.
    package static let roomMaximum: Int64 = 9_007_199_254_740_991

    /// The room.
    package let room: RoomId
    /// The account.
    package let user: UserId
    /// The room's version rules, creators and the levels in effect.
    package let facts: RoomPowerFacts
    /// The account's capabilities in the room, which judge every edit.
    let capabilities: RoomCapabilities
    /// The stored `m.room.power_levels` content the edits apply to.
    let content: JSONObject

    /// The account's own power.
    package var ownPower: EffectivePower {
        facts.power(of: user)
    }

    /// The highest level the account may give anyone: its own power, or the room's largest integer for a version 12
    /// creator, whose power stands above every integer.
    package var grantCeiling: Int64 {
        switch ownPower {
        case .level(let level): level
        case .creator: Self.roomMaximum
        }
    }

    /// The users the power levels name, by user ID.
    package var explicitUsers: [UserId: Int64] {
        facts.levels.users
    }

    /// The version 12 creators, whose power no level can change; empty for earlier versions.
    package var elevatedCreators: ElevatedCreators {
        ElevatedCreators(facts.creators)
    }

    /// The edit that sets `target` to `level`, or why it is refused before anything is queued.
    package func setting(_ target: PermissionTarget, to level: PowerLevel) -> PermissionDecision {
        if case .user(let member) = target, facts.creators.privilege == .aboveEveryInteger, facts.creators.contains(member) {
            return .refused(.creatorNotListed(member))
        }
        if case .user = target, level.value > grantCeiling {
            return .refused(.aboveGrantCeiling(grantCeiling))
        }
        let edit = SharedDocumentEdit.powerLevels(room, Self.patch(target, level), elevatedCreators)
        guard case .present(let proposed) = SharedDocumentMerge.overlay([edit], onto: .present(content)),
            let view = try? JSONDocument.parse(JSONValue.object(proposed).encoded()).root
        else {
            return .refused(.unreadableLevels)
        }
        switch capabilities.powerLevelChange(to: view) {
        case .allowed, .unknown: return .edit(edit)
        case .denied(let denial): return .refused(.denied(denial))
        }
    }

    /// The patch that sets `target` to `level`.
    private static func patch(_ target: PermissionTarget, _ level: PowerLevel) -> PowerLevelPatch {
        switch target {
        case .user(let user): .setUser(user, level)
        case .action(.scalar(let scalar)): .setDefault(Self.field(of: scalar), level)
        case .action(.event(let type)): .setEvent(type, level)
        case .action(.roomNotification): .setNotification(.room, level)
        }
    }

    /// The document field of a top-level level.
    private static func field(of scalar: PowerLevelScalar) -> PowerLevelDefault {
        switch scalar {
        case .usersDefault: .usersDefault
        case .eventsDefault: .eventsDefault
        case .stateDefault: .stateDefault
        case .ban: .ban
        case .redact: .redact
        case .kick: .kick
        case .invite: .invite
        }
    }

    /// The permissions of `room` as `user` reads them in a snapshot: unknown while the room's version, creators or
    /// power levels are not known; a room without a power-levels event is confirmed to have none to edit (its implied
    /// levels are in no document, and a write from scratch would drop them, DC 13.3).
    package static func read(of room: RoomId, for user: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> Knowledge<RoomPermissions>
    {
        let facts = RoomFacts(account: user)
        let capabilities = try facts.capabilities(of: room, in: snapshot)
        guard case .known(let power) = capabilities.powerReading else {
            if case .unknown(let reason) = capabilities.powerReading {
                return .unknown(reason)
            }
            return .unknown(.partialData)
        }
        switch try facts.state(StateTypes.powerLevels, of: room, in: snapshot) {
        case .content(let view):
            guard let object = try? JSONObject(json: view) else {
                return .unknown(.partialData)
            }
            return .known(RoomPermissions(room: room, user: user, facts: power, capabilities: capabilities, content: object))
        case .absent(.confirmed):
            return .confirmedAbsent
        case .absent(.unknown(let reason)):
            return .unknown(reason)
        }
    }
}

/// What a permission edit names.
package enum PermissionTarget: Sendable, Hashable {
    /// One member's level (`users`).
    case user(UserId)
    /// The level one action needs.
    case action(PermissionAction)
}

/// An action whose level Room Settings' Permissions section sets.
package enum PermissionAction: Sendable, Hashable {
    /// A top-level level: `events_default`, `state_default`, `users_default`, `invite`, `kick`, `ban` or `redact`.
    case scalar(PowerLevelScalar)
    /// One event type's level (`events`).
    case event(EventType)
    /// `notifications.room`: who may notify the whole room.
    case roomNotification
}

/// What a permission edit decided.
package enum PermissionDecision: Sendable, Equatable {
    /// Queue this edit.
    case edit(SharedDocumentEdit)
    /// Nothing is queued, for this reason.
    case refused(PermissionRefusal)
}

/// Why a permission edit is refused before anything is queued.
package enum PermissionRefusal: Error, Sendable, Equatable {
    /// A grant above the account's own power (the room's largest integer for a creator).
    case aboveGrantCeiling(Int64)
    /// A version 12 creator's power cannot be set: it stands above every integer and is never listed (rule 10.4).
    case creatorNotListed(UserId)
    /// The room's rules refuse the change (rules 6, 8 and 10.5 to 10.10, through `RoomCapabilities`).
    case denied(CapabilityDenial)
    /// The stored levels could not be read back after the edit (never the case for a stored, valid event).
    case unreadableLevels
}

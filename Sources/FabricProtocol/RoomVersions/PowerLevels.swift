package import FabricCore
package import FabricJSON

/// A room's power levels read under its version's rules, with the spec defaults applied (spec
/// `m.room.power_levels`; DC 6.6, 9.7).
///
/// Built only through `RoomVersionRules.powerLevels(from:creators:)` (a power levels event) or
/// `RoomVersionRules.powerLevelsWithoutEvent()` (a room with none), so the values always obey the version's
/// value rule and, in version 12, never list a creator. Capabilities and push context read it through
/// `effectivePower(of:creators:)` and `requiredLevel(toSend:as:)`.
///
/// ```swift
/// let levels = try rules.powerLevels(from: content, creators: creators)
/// let mayBan = levels.effectivePower(of: user, creators: creators).satisfies(levels.ban)
/// ```
package struct RoomPowerLevels: Sendable, Equatable {
    /// Whether the levels come from an event or are the defaults of a room without one.
    package let source: PowerLevelSource
    /// Level required to ban (default 50).
    package let ban: Int64
    /// Level required to invite (default 0).
    package let invite: Int64
    /// Level required to kick (default 50).
    package let kick: Int64
    /// Level required to redact another user's event (default 50).
    package let redact: Int64
    /// Level required to send a message event not listed in `events` (default 0).
    package let eventsDefault: Int64
    /// Level required to send a state event not listed in `events` (default 50).
    package let stateDefault: Int64
    /// Level of a user not listed in `users` (default 0).
    package let usersDefault: Int64
    /// Levels required per event type.
    package let events: [EventType: Int64]
    /// Levels of listed users.
    package let users: [UserId: Int64]
    /// Levels required per notification key (`room` defaults to 50).
    package let notifications: [String: Int64]
    /// The top-level levels the content states; the others hold their defaults. Auth rule 10.6 compares a
    /// property that was added or removed, not only one whose value changed, so a mirror of it needs to know
    /// which were present (DC 9.7).
    package let stated: Set<PowerLevelScalar>

    /// The value of one top-level level, stated or default.
    package func value(of scalar: PowerLevelScalar) -> Int64 {
        switch scalar {
        case .usersDefault: usersDefault
        case .eventsDefault: eventsDefault
        case .stateDefault: stateDefault
        case .ban: ban
        case .redact: redact
        case .kick: kick
        case .invite: invite
        }
    }

    /// The level required for an `@room` notification (`notifications.room`, default 50).
    package var roomNotificationLevel: Int64 {
        notifications["room"] ?? 50
    }

    /// The level required to send an event of `type`: its `events` entry, else the message or state
    /// default (spec `m.room.power_levels`; membership and redaction levels are separate fields).
    package func requiredLevel(toSend type: EventType, as kind: SentEventKind) -> Int64 {
        if let level = events[type] {
            return level
        }
        switch kind {
        case .message: return eventsDefault
        case .state: return stateDefault
        }
    }

    /// The power of `user`. A version 12 creator is above every integer whatever the levels say; otherwise a
    /// listed user has their level and everyone else `usersDefault`, except that in a room without power
    /// levels the creators of versions 1 to 11 have 100 (spec `users_default` notes).
    package func effectivePower(of user: UserId, creators: RoomCreators) -> EffectivePower {
        switch creators.privilege {
        case .aboveEveryInteger where creators.contains(user):
            return .creator
        case .aboveEveryInteger, .powerLevelsOnly:
            break
        }
        switch source {
        case .event:
            return .level(users[user] ?? usersDefault)
        case .noEvent:
            switch creators.privilege {
            case .powerLevelsOnly where creators.contains(user): return .level(100)
            case .powerLevelsOnly, .aboveEveryInteger: return .level(usersDefault)
            }
        }
    }
}

/// Reading power levels under the version's rules.
extension RoomVersionRules {
    /// The power levels of an `m.room.power_levels` event's `content`.
    ///
    /// Every value must satisfy the version's `PowerLevelValueRule` and every `users` key must be a user ID;
    /// in version 12 `users` must not list a creator (auth rule 10.4). Any violation throws: the server
    /// would have rejected such an event, so DC treats its key as absent (`StateContentValidity.invalid`).
    /// An empty key in `events` names no event type and is skipped.
    package func powerLevels(from content: JSONView, creators: RoomCreators) throws(PowerLevelsError) -> RoomPowerLevels {
        try readPowerLevels(from: content, creatorCheck: .against(creators))
    }

    /// The power levels of a room without an `m.room.power_levels` event: every default, users at 0 except
    /// the creators (`RoomPowerLevels.effectivePower(of:creators:)`).
    package func powerLevelsWithoutEvent() -> RoomPowerLevels {
        RoomPowerLevels(
            source: .noEvent, ban: 50, invite: 0, kick: 50, redact: 50, eventsDefault: 0, stateDefault: 50, usersDefault: 0,
            events: [:], users: [:], notifications: [:], stated: [])
    }

    /// Reads power levels, checking `users` against the creators when they are known. Top-level levels are read
    /// first, then `events`, `notifications` and `users`, so the error reported for content with several
    /// defects is always the same one.
    func readPowerLevels(from content: JSONView, creatorCheck: CreatorCheck) throws(PowerLevelsError) -> RoomPowerLevels {
        guard content.kind == .object else {
            throw .contentNotAnObject
        }
        let ban = try scalar(content, "ban", default: 50)
        let invite = try scalar(content, "invite", default: 0)
        let kick = try scalar(content, "kick", default: 50)
        let redact = try scalar(content, "redact", default: 50)
        let eventsDefault = try scalar(content, "events_default", default: 0)
        let stateDefault = try scalar(content, "state_default", default: 50)
        let usersDefault = try scalar(content, "users_default", default: 0)
        let events = try levelMap(content, "events").reduce(into: [EventType: Int64]()) { levels, entry in
            if let type = try? EventType(entry.key.rawValue) {
                levels[type] = entry.level
            }
        }
        let notifications = try levelMap(content, "notifications").reduce(into: [String: Int64]()) { $0[$1.key.rawValue] = $1.level }
        let users = try userLevels(content["users"])
        if case .against(let creators) = creatorCheck, creators.privilege == .aboveEveryInteger,
            let listed = creators.users.first(where: { users[$0] != nil })
        {
            throw .creatorListed(listed)
        }
        let stated = Set(PowerLevelScalar.allCases.filter { content[$0.key] != nil })
        return RoomPowerLevels(
            source: .event, ban: ban, invite: invite, kick: kick, redact: redact, eventsDefault: eventsDefault, stateDefault: stateDefault,
            usersDefault: usersDefault, events: events, users: users, notifications: notifications, stated: stated)
    }

    /// One top-level level, or `fallback` when absent.
    private func scalar(_ content: JSONView, _ key: JSONKey, default fallback: Int64) throws(PowerLevelsError) -> Int64 {
        guard let value = content[key] else {
            return fallback
        }
        do {
            return try powerLevelValues.level(from: value)
        } catch {
            throw .invalidValue(path: [.key(key)], error)
        }
    }

    /// The entries of an object of levels (`events`, `notifications`), or none when absent.
    private func levelMap(_ content: JSONView, _ key: JSONKey) throws(PowerLevelsError) -> [LevelEntry] {
        guard let map = content[key] else {
            return []
        }
        guard let members = try? map.members() else {
            throw .mapNotAnObject(key)
        }
        var entries: [LevelEntry] = []
        for member in members {
            do {
                entries.append(LevelEntry(key: member.key, level: try powerLevelValues.level(from: member.value)))
            } catch {
                throw .invalidValue(path: [.key(key), .key(member.key)], error)
            }
        }
        return entries
    }

    /// The `users` map; every key must be a user ID.
    private func userLevels(_ map: JSONView?) throws(PowerLevelsError) -> [UserId: Int64] {
        guard let map else {
            return [:]
        }
        guard let members = try? map.members() else {
            throw .mapNotAnObject("users")
        }
        var levels: [UserId: Int64] = [:]
        for member in members {
            guard let user = try? UserId(member.key.rawValue) else {
                throw .invalidUserId(member.key.rawValue)
            }
            do {
                levels[user] = try powerLevelValues.level(from: member.value)
            } catch {
                throw .invalidValue(path: [.key("users"), .key(member.key)], error)
            }
        }
        return levels
    }
}

/// Whether power levels come from an event.
package enum PowerLevelSource: Sendable, Equatable {
    /// An `m.room.power_levels` event.
    case event
    /// The room has no `m.room.power_levels` event (only possible before the creation events land).
    case noEvent
}

/// One top-level level of `m.room.power_levels` (spec auth rule 10.6 lists exactly these).
package enum PowerLevelScalar: Sendable, Hashable, CaseIterable {
    /// `users_default`.
    case usersDefault
    /// `events_default`.
    case eventsDefault
    /// `state_default`.
    case stateDefault
    /// `ban`.
    case ban
    /// `redact`.
    case redact
    /// `kick`.
    case kick
    /// `invite`.
    case invite

    /// The content key.
    package var key: JSONKey {
        switch self {
        case .usersDefault: "users_default"
        case .eventsDefault: "events_default"
        case .stateDefault: "state_default"
        case .ban: "ban"
        case .redact: "redact"
        case .kick: "kick"
        case .invite: "invite"
        }
    }
}

/// Whether an event to be sent is a message or a state event, which picks the default level.
package enum SentEventKind: Sendable, Equatable {
    /// A message event (`events_default`).
    case message
    /// A state event (`state_default`).
    case state
}

/// Whether reading power levels checks `users` against the room's creators.
enum CreatorCheck {
    /// The creators are known; version 12 refuses a listed creator.
    case against(RoomCreators)
    /// Validation without the create event (`validateStateContent`); the check happens when the levels are
    /// read with the creators.
    case skipped
}

/// One entry of an object of levels.
struct LevelEntry {
    /// The entry's key.
    let key: JSONKey
    /// The entry's level.
    let level: Int64
}

/// Why power-level content was refused.
package enum PowerLevelsError: Error, Sendable, Equatable {
    /// The content is not an object.
    case contentNotAnObject
    /// A value at `path` breaks the version's value rule.
    case invalidValue(path: [JSONPathComponent], PowerLevelValueError)
    /// `events`, `notifications` or `users` is present but not an object.
    case mapNotAnObject(JSONKey)
    /// A `users` key is not a user ID.
    case invalidUserId(String)
    /// Version 12: `users` lists a creator.
    case creatorListed(UserId)
}

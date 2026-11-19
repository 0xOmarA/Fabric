package import FabricCore
package import FabricJSON
package import FabricProtocol
package import FabricStore

/// What the account may do in one room: DC 9.7's mirror of the room version's authorization rules, a pure function of
/// the room's version, its `m.room.create`, its `m.room.power_levels`, the account's own membership and the room's
/// encryption (spec `rooms/v12.md` auth rules 4 to 10, `m.room.power_levels`, `redaction.yaml`).
///
/// Every question answers `allowed`, `denied` with the first rule that refuses, or `unknown` while an input has not
/// arrived (lazy or partial state, a room just joined), so a surface never hides an action only because state is
/// missing; the server stays authoritative. The one exception is Delete on an own event, offered only once
/// `redact(.own)` is known `allowed` (DC 9.7, R078). Every question except joining and leaving, which this value does not
/// answer, is denied while the account's own membership is not `join` (auth rules 4.2, 5.2, 6.1 and 6). Power reads
/// through `RoomPowerLevels.effectivePower(of:creators:)`, so a version 12 creator outranks every integer and can
/// never be kicked, banned or given a level, and versions 1 to 9 accept string integers while 10 and later refuse
/// them (`RoomVersionRules.powerLevels(from:creators:)`).
///
/// Sends are answered for the type on the wire. In an encrypted room Fabric encrypts every message event except
/// `m.room.redaction` and a reaction, which goes in its bare form as `m.reaction` (EI 1.17, `EncryptionDecision`; the
/// owner's report R19), so the server checks `m.room.encrypted`'s level for the others; while the room's encryption is
/// unknown, an answer on which both readings agree follows them and one where they differ is unknown. A redaction and a
/// reaction read their own type's level in every room.
///
/// ```swift
/// let capabilities = try RoomFacts(account: me).capabilities(of: room, in: snapshot)
/// if capabilities.redact(.others) == .allowed { menu.offer(.remove) }
/// if case .denied(.belowLevel(let required)) = capabilities.send(messageType) { composer.showCaption(for: required) }
/// ```
package struct RoomCapabilities: Sendable, Equatable {
    /// The account whose capabilities these are.
    package let user: UserId
    /// The room's version rules, creators and power levels, or why they are not known.
    package let powerReading: RoomPowerReading
    /// The account's own membership.
    package let membership: CapabilityMembership
    /// The room's encryption, which decides the type on the wire.
    package let encryption: CapabilityEncryption
    /// Whether another room replaced this one (its valid `m.room.tombstone` names a successor, `RoomUpgradeLinks`): the
    /// items that add to the conversation are absent in it for every power level (DESIGN 3.8.5, CR-W14-20), voting in a
    /// poll among them. Power cannot decide this: an upgrade only raises the old room's levels, and moderators keep theirs.
    package let upgrade: RoomUpgradeFact
    /// Whether the room's administrators turned link previews off (`org.matrix.room.preview_urls`).
    package let linkPreviews: RoomLinkPreviews

    /// The capabilities of `user` from the room's inputs (DC 9.7's pure function).
    /// By default the room has no successor and allows link previews.
    package init(
        user: UserId, powerReading: RoomPowerReading, membership: CapabilityMembership, encryption: CapabilityEncryption,
        upgrade: RoomUpgradeFact = .notUpgraded, linkPreviews: RoomLinkPreviews = .allowed
    ) {
        self.user = user
        self.upgrade = upgrade
        self.powerReading = powerReading
        self.membership = membership
        self.encryption = encryption
        self.linkPreviews = linkPreviews
    }

    /// The capabilities of `user` before anything was read: every answer is unknown.
    package static func notRead(user: UserId) -> RoomCapabilities {
        RoomCapabilities(
            user: user, powerReading: .unknown(.notYetLoaded), membership: .unknown(.notYetLoaded), encryption: .unknown)
    }

    /// Whether the account may send a message event whose plaintext type is `type`, read for the type on the wire:
    /// `m.room.encrypted` in an encrypted room for every type but `m.room.redaction` and `m.reaction`, which keep their
    /// own type in every room (auth rule 8; a reaction leaves bare, as `m.reaction`, DC 9.4's first named exception).
    package func send(_ type: EventType) -> CapabilityVerdict {
        guard type.rawValue != WireTypes.redaction, type.rawValue != WireTypes.reaction else {
            return sendOnWire(type.rawValue)
        }
        switch encryption {
        case .encrypted: return sendOnWire(WireTypes.encrypted)
        case .unencrypted: return sendOnWire(type.rawValue)
        case .unknown: return CapabilityVerdict.agreeing(sendOnWire(type.rawValue), sendOnWire(WireTypes.encrypted))
        }
    }

    /// Whether the account may send the state event `type` under `stateKey` (auth rules 6 to 9): the invite level for
    /// `m.room.third_party_invite` (rule 7), else the type's level, and never another user's key (rule 9).
    ///
    /// `m.room.member` is answered for the account's own key only (a profile change in the room, which needs nothing
    /// but the membership); another member's key is a membership change, which `invite`, `kick`, `ban` and `unban`
    /// answer.
    package func sendState(_ type: EventType, stateKey: String) -> CapabilityVerdict {
        sendState(named: type.rawValue, stateKey: stateKey)
    }

    /// Whether the account may invite a user whose membership is `target` (auth rule 4): never one who is joined or
    /// banned, even for an admin.
    package func invite(_ target: TargetMembership) -> CapabilityVerdict {
        let membershipRule: CapabilityVerdict =
            switch target {
            case .current(.join): .denied(.targetMembership(.join))
            case .current(.ban): .denied(.targetMembership(.ban))
            case .current, .notAMember: .allowed
            case .unknown(let reason): .unknown(.targetMembership(reason))
            }
        return joined.and(membershipRule).and(reaching { levels in RequiredLevel(source: .invite, level: levels.invite) })
    }

    /// Whether the account may remove `target` (a joined, invited or knocking member) from the room: the kick level,
    /// and the target's power strictly below the account's (auth rule 5.4). A banned person is unbanned instead.
    package func kick(_ target: UserId) -> CapabilityVerdict {
        joined.and(reaching { levels in RequiredLevel(source: .kick, level: levels.kick) }).and(outranking(target))
    }

    /// Whether the account may ban `target`: the ban level, and the target's power strictly below the account's
    /// (auth rule 6.2).
    package func ban(_ target: UserId) -> CapabilityVerdict {
        joined.and(reaching { levels in RequiredLevel(source: .ban, level: levels.ban) }).and(outranking(target))
    }

    /// Whether the account may lift the ban of `target`: both the ban and the kick level, and the target's power
    /// strictly below the account's (auth rules 5.3 and 5.4; the note after the rules).
    package func unban(_ target: UserId) -> CapabilityVerdict {
        joined.and(reaching { levels in RequiredLevel(source: .ban, level: levels.ban) })
            .and(reaching { levels in RequiredLevel(source: .kick, level: levels.kick) })
            .and(outranking(target))
    }

    /// Whether the account may redact events of `whose` sender: its own at the `m.room.redaction` event level (from
    /// `events`, else `events_default`), another user's at that level and also the room's `redact` level
    /// (`redaction.yaml`, `m.room.power_levels`). A redaction is never encrypted, so it reads its own type's level in
    /// every room.
    package func redact(_ whose: RedactedSender) -> CapabilityVerdict {
        let own = sendOnWire(WireTypes.redaction)
        switch whose {
        case .own: return own
        case .others: return own.and(reaching { levels in RequiredLevel(source: .redact, level: levels.redact) })
        }
    }

    /// Whether an `@room` mention of the account notifies the room (`m.room.power_levels` `notifications.room`, default
    /// 50; push rule `.m.rule.is_room_mention` checks `sender_notification_permission`): the account is joined and its
    /// power reaches the level.
    package var mentionRoom: CapabilityVerdict {
        joined.and(reaching { levels in RequiredLevel(source: .roomNotification, level: levels.roomNotificationLevel) })
    }

    /// Whether the account may replace the room's power levels with `content` (auth rules 6, 8 and 10): the first
    /// rule the change breaks, read under the room version's value rules.
    package func powerLevelChange(to content: JSONView) -> CapabilityVerdict {
        guard case .known(let facts) = powerReading else {
            return sendPowerLevels
        }
        do {
            return powerLevelChange(to: try facts.rules.powerLevels(from: content, creators: facts.creators))
        } catch .creatorListed(let creator) {
            return sendPowerLevels.and(.denied(.powerLevelChange(.creatorListed(creator))))
        } catch {
            return sendPowerLevels.and(.denied(.powerLevelChange(.invalidContent(error))))
        }
    }

    /// Whether the account may replace the room's power levels with `proposed` (auth rules 6, 8 and 10.5 to 10.10).
    package func powerLevelChange(to proposed: RoomPowerLevels) -> CapabilityVerdict {
        guard case .known(let facts) = powerReading else {
            return sendPowerLevels
        }
        return sendPowerLevels.and(
            PowerLevelChangeRules(own: facts.power(of: user), creators: facts.creators, sender: user).check(from: facts.levels, to: proposed))
    }

    /// The levels the account may give `target` in one power-level change: up to its own power for a member it may
    /// edit (rules 10.9 and 10.10), its own entry included so it may lower itself; none for a version 12 creator,
    /// whose power the levels cannot hold (rule 10.4), or for a member listed at or above the account's power.
    package func assignableLevels(for target: UserId) -> LevelAssignment {
        let facts: RoomPowerFacts
        switch (powerReading, joined) {
        case (_, .denied(let denial)): return .denied(denial)
        case (.unknown(let reason), _): return .unknown(.power(reason))
        case (.known(let known), _): facts = known
        }
        let own = facts.power(of: user)
        let editable: CapabilityVerdict
        if facts.creators.privilege == .aboveEveryInteger, facts.creators.contains(target) {
            editable = .denied(.powerLevelChange(.creatorListed(target)))
        } else if target != user, let current = facts.levels.users[target], EffectivePower.level(current) >= own {
            editable = .denied(.powerLevelChange(.userAtOrAboveOwn(target)))
        } else {
            editable = .allowed
        }
        return LevelAssignment(sendPowerLevels.and(editable), ceiling: own)
    }

    /// The power of `user` in the room, a version 12 creator's above every integer.
    package func power(of user: UserId) -> Knowledge<EffectivePower> {
        switch powerReading {
        case .known(let facts): .known(facts.power(of: user))
        case .unknown(let reason): .unknown(reason)
        }
    }

    /// The role words a member list shows for `user`: Creator for a version 12 creator, Admin at 100 or more,
    /// Moderator at 50 or more, Member otherwise. Display never depends on the account's membership.
    package func role(of user: UserId) -> Knowledge<RoomRole> {
        power(of: user).map(RoomRole.init)
    }

    /// The membership precondition of every question here (auth rules 4.2, 5.2, 6.1 and 6).
    private var joined: CapabilityVerdict {
        switch membership {
        case .joined: .allowed
        case .notJoined(let fact): .denied(.notJoined(fact))
        case .unknown(let reason): .unknown(.membership(reason))
        }
    }

    /// Whether the account may send any `m.room.power_levels` (rules 6 and 8).
    private var sendPowerLevels: CapabilityVerdict {
        sendState(named: WireTypes.powerLevels, stateKey: "")
    }

    /// `sendState(_:stateKey:)` for the type named by `raw`.
    private func sendState(named raw: String, stateKey: String) -> CapabilityVerdict {
        if raw == WireTypes.member {
            return joined.and(stateKey == user.rawValue ? .allowed : .denied(.otherUsersStateKey))
        }
        if raw == WireTypes.thirdPartyInvite {
            return joined.and(reaching { levels in RequiredLevel(source: .invite, level: levels.invite) })
        }
        let level = joined.and(reaching { levels in RequiredLevel(source: .send(wireType: raw), level: levels.requiredLevel(toSendNamed: raw, as: .state)) })
        return level.and(stateKey.hasPrefix("@") && stateKey != user.rawValue ? .denied(.otherUsersStateKey) : .allowed)
    }

    /// Whether the account may send a message event whose type on the wire is `raw` (rules 6 and 8).
    private func sendOnWire(_ raw: String) -> CapabilityVerdict {
        joined.and(reaching { levels in RequiredLevel(source: .send(wireType: raw), level: levels.requiredLevel(toSendNamed: raw, as: .message)) })
    }

    /// Whether the account's power reaches the level `requirement` reads from the room's levels.
    private func reaching(_ requirement: (RoomPowerLevels) -> RequiredLevel) -> CapabilityVerdict {
        switch powerReading {
        case .unknown(let reason):
            return .unknown(.power(reason))
        case .known(let facts):
            let required = requirement(facts.levels)
            return facts.power(of: user).satisfies(required.level) ? .allowed : .denied(.belowLevel(required))
        }
    }

    /// Whether `target`'s power is strictly below the account's (rules 5.4 and 6.2).
    private func outranking(_ target: UserId) -> CapabilityVerdict {
        switch powerReading {
        case .unknown(let reason):
            return .unknown(.power(reason))
        case .known(let facts):
            let theirs = facts.power(of: target)
            return theirs < facts.power(of: user) ? .allowed : .denied(.targetNotOutranked(theirs))
        }
    }
}

/// The room's power inputs, or why they are not known.
package enum RoomPowerReading: Sendable, Equatable {
    /// The version rules, creators and power levels in effect.
    case known(RoomPowerFacts)
    /// The create event or the power levels have not arrived, or do not read (an invalid or unknown-version event).
    case unknown(UnknownReason)
}

/// The power inputs of one room: the version's rules, the creators of its create event and its power levels.
package struct RoomPowerFacts: Sendable, Equatable {
    /// The room version's rules.
    package let rules: RoomVersionRules
    /// The room's creators.
    package let creators: RoomCreators
    /// The power levels in effect: the event's, or the version's defaults when the room has none.
    package let levels: RoomPowerLevels

    /// Facts from their parts.
    package init(rules: RoomVersionRules, creators: RoomCreators, levels: RoomPowerLevels) {
        self.rules = rules
        self.creators = creators
        self.levels = levels
    }

    /// The power of `user` under these facts.
    package func power(of user: UserId) -> EffectivePower {
        levels.effectivePower(of: user, creators: creators)
    }
}

/// Whether a room was upgraded into another (its `m.room.tombstone` names a replacement room the store holds as valid).
package enum RoomUpgradeFact: Sendable, Equatable {
    /// It was not, or no tombstone is held.
    case notUpgraded
    /// It continues in another room.
    case upgraded
}

/// The account's own membership as the capabilities read it.
package enum CapabilityMembership: Sendable, Equatable {
    /// Joined: the questions read the power levels.
    case joined
    /// Any other membership: every question is denied.
    case notJoined(OwnMembershipFact)
    /// Not known yet.
    case unknown(UnknownReason)

    /// The capability membership of an own-membership reading.
    package init(_ reading: Knowledge<OwnMembershipFact>) {
        switch reading {
        case .known(.joined): self = .joined
        case .known(let fact): self = .notJoined(fact)
        case .confirmedAbsent: self = .unknown(.partialData)
        case .unknown(let reason): self = .unknown(reason)
        case .unavailable: self = .unknown(.notYetLoaded)
        }
    }
}

/// The room's encryption as the type on the wire needs it.
package enum CapabilityEncryption: Sendable, Equatable {
    /// Encrypted: message events go out as `m.room.encrypted`.
    case encrypted
    /// Confirmed unencrypted: message events go out as themselves.
    case unencrypted
    /// Not known yet: a send answer must hold for both types.
    case unknown

    /// The capability encryption of DC 9.4's sticky state.
    package init(_ encryption: RoomEncryption) {
        switch encryption {
        case .encrypted: self = .encrypted
        case .unencrypted: self = .unencrypted
        case .unknown: self = .unknown
        }
    }
}

/// A target's membership as `invite` needs it.
package enum TargetMembership: Sendable, Equatable {
    /// The membership the target's current member event states.
    case current(Membership)
    /// The room's complete member list holds no member event for the target.
    case notAMember
    /// The member list cannot tell.
    case unknown(UnknownReason)
}

/// Whose events a redaction removes.
package enum RedactedSender: Sendable, Hashable {
    /// The account's own.
    case own
    /// Another user's.
    case others
}

/// One capability answer.
package enum CapabilityVerdict: Sendable, Equatable {
    /// The room's rules allow it.
    case allowed
    /// The room's rules refuse it, for this first reason.
    case denied(CapabilityDenial)
    /// An input is missing; the surface keeps the action and the server decides.
    case unknown(CapabilityUnknown)

    /// Both this and `next` must hold: a denial wins (this one first, in rule order), then an unknown, then allowed.
    func and(_ next: @autoclosure () -> CapabilityVerdict) -> CapabilityVerdict {
        if case .denied = self {
            return self
        }
        let second = next()
        switch (self, second) {
        case (_, .denied): return second
        case (.unknown, _): return self
        case (_, .unknown), (_, .allowed): return second
        }
    }

    /// The answer of two readings of one send while the room's encryption is unknown: the shared answer when both
    /// allow or both deny (the lower requirement when both deny, which the account misses either way), otherwise
    /// unknown.
    static func agreeing(_ plaintext: CapabilityVerdict, _ encrypted: CapabilityVerdict) -> CapabilityVerdict {
        switch (plaintext, encrypted) {
        case (.allowed, .allowed): return .allowed
        case (.denied(.belowLevel(let first)), .denied(.belowLevel(let second))):
            return .denied(.belowLevel(first.level <= second.level ? first : second))
        case (.denied, .denied), (.unknown, _): return plaintext
        case (_, .unknown): return encrypted
        case (.allowed, .denied), (.denied, .allowed): return .unknown(.encryption)
        }
    }
}

/// Why the room's rules refuse an action.
package enum CapabilityDenial: Sendable, Equatable {
    /// The account's own membership is not `join`.
    case notJoined(OwnMembershipFact)
    /// The account's power is below the level the action needs.
    case belowLevel(RequiredLevel)
    /// The target's power, given here, is not strictly below the account's.
    case targetNotOutranked(EffectivePower)
    /// An invite of someone already joined or banned (auth rule 4.3).
    case targetMembership(Membership)
    /// A state key naming another user (auth rule 9).
    case otherUsersStateKey
    /// A power-level change breaks this part of auth rule 10.
    case powerLevelChange(PowerLevelViolation)
}

/// The level an action needs and the field of the power levels that sets it.
package struct RequiredLevel: Sendable, Equatable {
    /// The field the level comes from.
    package let source: LevelSource
    /// The level.
    package let level: Int64

    /// A requirement from its parts.
    package init(source: LevelSource, level: Int64) {
        self.source = source
        self.level = level
    }
}

/// The power-level field a requirement reads.
package enum LevelSource: Sendable, Equatable {
    /// The send level of the event type on the wire (`events`, else `events_default` or `state_default`):
    /// `m.room.encrypted` for an encrypted room's messages.
    case send(wireType: String)
    /// `invite`.
    case invite
    /// `kick`.
    case kick
    /// `ban`.
    case ban
    /// `redact`.
    case redact
    /// `notifications.room`: the level an `@room` mention needs to notify the room.
    case roomNotification
}

/// Which part of auth rule 10 a power-level change breaks.
package enum PowerLevelViolation: Sendable, Equatable {
    /// 10.1 to 10.3: the content does not read under the room version's value rules.
    case invalidContent(PowerLevelsError)
    /// 10.4: `users` lists a version 12 creator.
    case creatorListed(UserId)
    /// 10.6: a top-level level whose current or new value is above the account's power is added, changed or
    /// removed.
    case levelAboveOwn(PowerLevelScalar)
    /// 10.7 and 10.8: an `events` entry whose current or new value is above the account's power is changed.
    case eventLevelAboveOwn(EventType)
    /// 10.7 and 10.8: a `notifications` entry whose current or new value is above the account's power is changed.
    case notificationLevelAboveOwn(String)
    /// 10.9: another user's entry whose current value is at or above the account's power is changed or removed.
    case userAtOrAboveOwn(UserId)
    /// 10.10: a user's entry is given a value above the account's power.
    case userRaisedAboveOwn(UserId)
}

/// What levels the account may give one member.
package enum LevelAssignment: Sendable, Equatable {
    /// Any level up to this power (a version 12 creator's: any integer).
    case upTo(EffectivePower)
    /// None, for this reason.
    case denied(CapabilityDenial)
    /// Not known yet.
    case unknown(CapabilityUnknown)

    /// The assignment `verdict` allows, up to `ceiling`.
    init(_ verdict: CapabilityVerdict, ceiling: EffectivePower) {
        switch verdict {
        case .allowed: self = .upTo(ceiling)
        case .denied(let denial): self = .denied(denial)
        case .unknown(let missing): self = .unknown(missing)
        }
    }
}

/// Which input a capability answer is missing.
package enum CapabilityUnknown: Sendable, Equatable {
    /// The create event or the power levels.
    case power(UnknownReason)
    /// The account's own membership.
    case membership(UnknownReason)
    /// The room's encryption, on which the two readings of a send differ.
    case encryption
    /// The target's membership.
    case targetMembership(UnknownReason)
}

/// The role words of a member's power (DESIGN [S13], [S18]).
package enum RoomRole: Sendable, Hashable {
    /// A version 12 creator, above every level.
    case creator
    /// Power 100 or more.
    case admin
    /// Power 50 or more.
    case moderator
    /// Below 50.
    case member

    /// The role of `power`.
    init(_ power: EffectivePower) {
        switch power {
        case .creator: self = .creator
        case .level(let level) where level >= 100: self = .admin
        case .level(let level) where level >= 50: self = .moderator
        case .level: self = .member
        }
    }
}

/// The event types the capabilities name on the wire.
enum WireTypes {
    /// Encrypted message events.
    static let encrypted = "m.room.encrypted"
    /// A reaction, sent as itself in every room.
    static let reaction = "m.reaction"
    /// Redactions, never encrypted.
    static let redaction = "m.room.redaction"
    /// Member events.
    static let member = "m.room.member"
    /// Third-party invites (auth rule 7).
    static let thirdPartyInvite = "m.room.third_party_invite"
    /// Power levels.
    static let powerLevels = "m.room.power_levels"
}

/// Levels by the type's text, for the types the capabilities name on the wire.
extension RoomPowerLevels {
    /// The level required to send the type named `raw`: its `events` entry, else the default of `kind`. A text that is
    /// not a valid event type can have no `events` entry (reading skips such keys), so the default applies to it.
    func requiredLevel(toSendNamed raw: String, as kind: SentEventKind) -> Int64 {
        guard let type = try? EventType(raw) else {
            return requiredLevelByDefault(as: kind)
        }
        return requiredLevel(toSend: type, as: kind)
    }

    /// The default send level of `kind`.
    private func requiredLevelByDefault(as kind: SentEventKind) -> Int64 {
        switch kind {
        case .message: eventsDefault
        case .state: stateDefault
        }
    }
}

/// Whether a room lets its members' clients ask for link previews: its state event `org.matrix.room.preview_urls`
/// (state key `""`) with `disable: true` turns them off for the room. The event is not in the specification; Fabric reads
/// and honours it, since a preview hands the homeserver a link's address and the room's administrators said no, and
/// shows no control that sets it.
package enum RoomLinkPreviews: Sendable, Equatable {
    /// Allowed: no such event, one without `disable: true`, or state not read yet (the server stays authoritative).
    case allowed
    /// The room turned them off.
    case turnedOff

    /// The event's type.
    package static let stateType = "org.matrix.room.preview_urls"

    /// The setting a reading of the event gives.
    package init(_ reading: StateKeyReading) {
        guard case .content(let content) = reading, (try? content.decode(Bool.self, at: "disable")) == true else {
            self = .allowed
            return
        }
        self = .turnedOff
    }
}

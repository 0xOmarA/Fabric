package import FabricCore
package import FabricRichText
package import FabricSync

/// Whether the composer hands a room command to the window or keeps it (ES 1.8.6 rule 10, the W2.6 repair, CR-W14-22):
/// a `/invite`, `/kick`, `/ban`, `/unban` or `/topic` that the account's capabilities (ES 1.4.7) or the room's
/// `RoomCapabilities` (DC 9.7) already refuse is not sent, so the text stays in the field with that command's notice.
/// `/myroomnick` is a state write too (the own `m.room.member` event), so a guest's stays in the field on a server
/// before v1.2; the room's rules never refuse it, since a joined member may always change its own name.
///
/// Only a known denial keeps a command: while the room's rules are not read, or an answer is unknown, the command is
/// carried out and the server decides, and a refusal then takes a sheet. `/invite` is judged on the account's power
/// only; whether the person is already in the room is the inviter's answer.
///
/// ```swift
/// switch SlashCommandGate.verdict(for: action, account: capabilities.current, room: rules.current, names: names) {
/// case .carryOut: window.perform(action)
/// case .refused(let refusal): composer.keep(text, notice: refusal)
/// case .needsFullAccount(let action): composer.keep(text); host.explain(action)
/// }
/// ```
nonisolated package enum SlashCommandGate {
    /// What becomes of `action` for an account of `account` in a room whose rules read `room`; a refused target is named
    /// through `names`, else by its user ID.
    package static func verdict(for action: SlashAction, account: AccountCapabilities, room: RoomRules, names: some MentionNameLookup)
        -> SlashGateVerdict
    {
        if case .roomNick = action, account.availability(of: .setRoomNickname) != .offered {
            return .needsFullAccount(.setRoomNickname)
        }
        guard let check = PoweredCheck(action) else {
            return .carryOut
        }
        guard account.availability(of: check.command.accountAction) == .offered else {
            return .needsFullAccount(check.command.accountAction)
        }
        guard case .read(let capabilities) = room, case .denied(let denial) = check.verdict(in: capabilities) else {
            return .carryOut
        }
        return .refused(SlashRefusal(command: check.command, denial: denial, target: check.target, names: names))
    }
}

/// What the composer does with a room command.
nonisolated package enum SlashGateVerdict: Sendable, Equatable {
    /// Hand it to the window.
    case carryOut
    /// Keep the text and show this refusal's notice; nothing is sent.
    case refused(SlashRefusal)
    /// Keep the text and explain that the action needs a full account or a newer server (ES 1.4.7).
    case needsFullAccount(AccountAction)
}

/// The room's power rules as the composer has them.
package enum RoomRules: Sendable, Equatable {
    /// Not read (a composer outside a room's timeline, a test double): no command is refused for the room's rules.
    case notRead
    /// The room's capabilities now.
    case read(RoomCapabilities)
}

/// A room command the room's rules refuse, and why (DESIGN 3.11's notice rows).
nonisolated package struct SlashRefusal: Sendable, Equatable {
    /// The command.
    package let command: PoweredCommand
    /// Why it is refused.
    package let reason: SlashRefusalReason

    /// A refusal from its parts.
    package init(command: PoweredCommand, reason: SlashRefusalReason) {
        self.command = command
        self.reason = reason
    }

    /// The refusal of `command` for `denial`; a target the account does not outrank is named through `names`.
    package init(command: PoweredCommand, denial: CapabilityDenial, target: SlashTarget, names: some MentionNameLookup) {
        self.command = command
        switch (denial, target) {
        case (.targetNotOutranked, .user(let user)):
            let shown: UserText =
                switch names.name(for: .user(user)) {
                case .known(let name): name
                case .unknown: UserText(user.rawValue)
                }
            reason = .targetNotOutranked(user, shownAs: shown)
        case (.targetNotOutranked, .room), (.notJoined, _), (.belowLevel, _), (.targetMembership, _), (.otherUsersStateKey, _),
            (.powerLevelChange, _):
            reason = .lacksPower
        }
    }
}

/// Why a room command is refused.
nonisolated package enum SlashRefusalReason: Sendable, Equatable {
    /// The account's power (or its membership) does not allow the command in this room.
    case lacksPower
    /// The target's power is the same as the account's or higher; the notice names the target as `shownAs`.
    case targetNotOutranked(UserId, shownAs: UserText)
}

/// Whom a room command acts on.
nonisolated package enum SlashTarget: Sendable, Equatable {
    /// A member.
    case user(UserId)
    /// The room itself (`/topic`).
    case room
}

/// The room commands that need power (DESIGN 3.11, CR-W14-22, CR-W14-19).
nonisolated package enum PoweredCommand: Sendable, Equatable {
    /// `/invite`.
    case invite
    /// `/kick`.
    case kick
    /// `/ban`.
    case ban
    /// `/unban`.
    case unban
    /// `/topic`.
    case topic

    /// The account action whose availability decides the command for a guest (ES 1.4.7).
    package var accountAction: AccountAction {
        switch self {
        case .invite: .invite
        case .kick: .removeMember
        case .ban: .ban
        case .unban: .unban
        case .topic: .changeRoomSettings
        }
    }
}

/// One command's question to the room's capabilities.
nonisolated private enum PoweredCheck {
    /// `/invite` of this user.
    case invite(UserId)
    /// `/kick` of this member.
    case kick(UserId)
    /// `/ban` of this member.
    case ban(UserId)
    /// `/unban` of this member.
    case unban(UserId)
    /// `/topic`.
    case topic

    /// The check of `action`, `nil` for a command that needs no power (`/join`, `/leave`, `/myroomnick`, a message).
    init?(_ action: SlashAction) {
        switch action {
        case .invite(let user): self = .invite(user)
        case .kick(let user, _): self = .kick(user)
        case .ban(let user, _): self = .ban(user)
        case .unban(let user, _): self = .unban(user)
        case .topic: self = .topic
        case .roomNick, .join, .leave, .invalidArgument: return nil
        }
    }

    /// The command.
    var command: PoweredCommand {
        switch self {
        case .invite: .invite
        case .kick: .kick
        case .ban: .ban
        case .unban: .unban
        case .topic: .topic
        }
    }

    /// Whom the command acts on.
    var target: SlashTarget {
        switch self {
        case .invite(let user), .kick(let user), .ban(let user), .unban(let user): .user(user)
        case .topic: .room
        }
    }

    /// The capabilities' answer for this command.
    func verdict(in capabilities: RoomCapabilities) -> CapabilityVerdict {
        switch self {
        case .invite: capabilities.invite(.unknown(.notYetLoaded))
        case .kick(let user): capabilities.kick(user)
        case .ban(let user): capabilities.ban(user)
        case .unban(let user): capabilities.unban(user)
        case .topic: Self.topicVerdict(in: capabilities)
        }
    }

    /// Whether the account may send `m.room.topic`.
    private static func topicVerdict(in capabilities: RoomCapabilities) -> CapabilityVerdict {
        do throws(IdentifierError) {
            return capabilities.sendState(try EventType("m.room.topic"), stateKey: "")
        } catch {
            return .unknown(.power(.partialData))
        }
    }
}

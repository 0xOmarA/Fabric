package import FabricCore
internal import FabricJSON
package import FabricPresentation
package import FabricStore
package import FabricSync
package import FabricUI
package import FabricWork
internal import os

/// Removing, banning and unbanning one member on the room's lane (`sync.membership`, DC 12.1): the composer's `/kick`,
/// `/ban` and `/unban` (ES 1.8.6 rule 10) and Room Settings › Moderation's Unban (DESIGN 3.18.8) submit through it.
///
/// Before it queues anything it reads the room's `RoomCapabilities` (DC 9.7) from the store: a known denial (the
/// account's level below `kick` or `ban`, both for an unban, or a target whose level is the same as the account's or
/// higher, a version 12 creator included) records nothing and throws `notPermitted` (the W2.6 repair, R113, R054). An
/// unknown answer, or a store that cannot be read now, queues the command: the server is authoritative and the state
/// may be partial. A guest's command reaches its member state write through the membership kind's guest route
/// (DC 9.10).
///
/// ```swift
/// let moderation = RoomModeration(user: me, commands: commands, readers: readers)
/// try await moderation.moderate(bob, .ban, reason: .stated("spam"), in: room)
/// ```
nonisolated package struct RoomModeration: Sendable {
    /// The account's user, whose power the capabilities read.
    private let user: UserId
    /// The account's commands.
    private let commands: any CommandSubmitter
    /// The account's reader pool, where the room's rules are read.
    private let readers: ReaderPool

    /// The moderation of the account of `user`, submitted through `commands`, its rules read through `readers`.
    package init(user: UserId, commands: any CommandSubmitter, readers: ReaderPool) {
        self.user = user
        self.commands = commands
        self.readers = readers
    }

    /// Queues `moderation` of `member` in `room` with `reason`, unless the room's rules already refuse it; the receipt
    /// names the queued command, which `IntentFollower` follows to the server's answer (`MemberMembershipLanded`).
    @discardableResult
    package func moderate(_ member: UserId, _ moderation: Moderation, reason: StatedReason, in room: RoomId) async throws(ModerationFailure) -> CommandReceipt {
        if case .denied(let denial) = await verdict(of: moderation, of: member, in: room) {
            throw .notPermitted(moderation, denial)
        }
        let action: MembershipAction =
            switch moderation {
            case .ban: .ban(member)
            case .kick: .kick(member)
            case .unban: .unban(member)
            }
        do {
            return try await commands.submit(try RoomCommands.command(MembershipCommand(room: room, action: action, reason: reason), lane: .serial(.room(room))))
        } catch {
            throw .notRecorded(error)
        }
    }

    /// What the room's capabilities answer for `moderation` of `member` now; unknown when the store cannot be read.
    private func verdict(of moderation: Moderation, of member: UserId, in room: RoomId) async -> CapabilityVerdict {
        let facts = RoomFacts(account: user)
        let capabilities: RoomCapabilities
        do {
            capabilities = try await readers.read { snapshot throws(StoreFailure) in try facts.capabilities(of: room, in: snapshot) }.value
        } catch {
            Log.ui.error("a room's rules could not be read before a moderation: \(cases: error)")
            return .unknown(.power(.partialData))
        }
        switch moderation {
        case .ban: return capabilities.ban(member)
        case .kick: return capabilities.kick(member)
        case .unban: return capabilities.unban(member)
        }
    }
}

/// Which moderation a command asks for.
nonisolated package enum Moderation: Sendable, Equatable {
    /// `/ban`: the member is removed and cannot join again until unbanned.
    case ban
    /// `/kick`: the member is removed and may join again.
    case kick
    /// `/unban` and Room Settings' Unban: the banned person may join again.
    case unban

    /// The composer's command of this moderation, whose sentence a refusal says.
    package var command: PoweredCommand {
        switch self {
        case .ban: .ban
        case .kick: .kick
        case .unban: .unban
        }
    }
}

/// Why a moderation recorded nothing.
nonisolated package enum ModerationFailure: Error, Sendable, Equatable {
    /// The room's rules refuse it, for this reason (DC 9.7).
    case notPermitted(Moderation, CapabilityDenial)
    /// It could not be recorded in the account's inbox.
    case notRecorded(CommandSubmitFailure)
}

/// Room Settings › Moderation's Unban (DESIGN 3.18.8): `sync.membership` unban on the room's lane, queued offline as
/// well, refused before queueing when the room's rules deny it.
nonisolated package struct RoomUnbanner: RoomUnbanning {
    /// The account's moderation.
    private let moderation: RoomModeration

    /// The unbanner of the account `moderation` submits for.
    package init(moderation: RoomModeration) {
        self.moderation = moderation
    }

    /// Queues the unban of `user` in `room`, unless the room's rules refuse it.
    package func unban(_ user: UserId, in room: RoomId, reason: StatedReason) async -> UnbanOutcome {
        do throws(ModerationFailure) {
            try await moderation.moderate(user, .unban, reason: reason, in: room)
            return .queued
        } catch {
            switch error {
            case .notPermitted(_, let denial): return .notPermitted(denial)
            case .notRecorded(let failure):
                Log.ui.error("an unban could not be recorded: \(cases: failure)")
                return .failed(.storage)
            }
        }
    }
}

/// A Remove, Ban or Unban the server took: the person's member event in the store states the membership it leaves them
/// in (`leave` after a removal or an unban, `ban` after a ban). The window checks the rules before it submits, so the
/// membership it waits for is not the one the person had (a banned person is never removed, a joined one never unbanned).
nonisolated package struct MemberMembershipLanded: CommandEffect {
    /// The room.
    let room: RoomId
    /// The person moderated.
    let member: UserId
    /// The account's user, whose store is read.
    let account: UserId
    /// The membership the moderation leaves.
    let membership: String

    /// The landing of `moderation` of `member` in `room` by the account of `account`.
    package init(_ moderation: Moderation, of member: UserId, in room: RoomId, account: UserId) {
        self.room = room
        self.member = member
        self.account = account
        membership =
            switch moderation {
            case .ban: "ban"
            case .kick, .unban: "leave"
            }
    }

    /// Whether the store shows the person in the membership the moderation leaves.
    package func holds(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .content(let content) = try RoomFacts(account: account).state("m.room.member", stateKey: member.rawValue, of: room, in: snapshot)
        else {
            return false
        }
        return (try? content.decode(String.self, at: "membership")) == membership
    }
}

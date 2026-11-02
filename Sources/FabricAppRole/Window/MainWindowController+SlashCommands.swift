internal import AppKit
internal import FabricAPI
internal import FabricAccount
internal import FabricCore
internal import FabricPresentation
internal import FabricRichText
internal import FabricSync
internal import FabricUI
internal import os

/// The composer's room commands (ES 1.8.6 rule 10): the composer empties itself and hands each command that is not a
/// message to the window, which carries it out for the composer's room through the same backends as the menus and forms.
///
/// | Command | Effect |
/// |---------|--------|
/// | `/invite @user` | Invite People's `sync.membership` invite |
/// | `/topic text` | Room Info's `m.room.topic` change |
/// | `/myroomnick name` | the own `m.room.member` event again with the new display name |
/// | `/ban @user reason`, `/kick @user reason`, `/unban @user reason` | `sync.membership` ban, kick or unban with the reason |
/// | `/join #alias` or `/join !room` | the alias resolved by the server, then a `sync.membership` join, and the room shown once joined |
/// | `/leave` | Room › Leave, which asks first |
///
/// Typing a command with its argument is the user's decision, so only `/leave`, which names nothing, asks like the menu it
/// stands for. What could not be done is said in a sheet, since the composer no longer holds the text.
extension MainWindowController {
    /// Carries out `action`, typed in the composer of `room` of the shown account.
    func performSlashCommand(_ action: SlashAction, in room: RoomId) {
        guard let session else {
            return
        }
        statistics.slashCommands += 1
        let surface = session.surface
        let slash = RoomSlashCommands(user: surface.account.userId, commands: surface.commands, readers: surface.readers, settings: surface.forms.settings)
        switch action {
        case .invite(let user):
            invite(user, to: room, through: surface.admin.inviter)
        case .topic(let topic):
            tasks.spawn { [weak self] in
                switch await slash.setTopic(topic, in: room) {
                case .applied: break
                case .failed(let failure): self?.tell(RoomAdminCopy.failure(failure))
                case .refused(let refusal): self?.tell(RoomCopy.refusal(refusal))
                }
            }
        case .roomNick(let name):
            tasks.spawn { [weak self] in
                do throws(RoomNickFailure) {
                    try await slash.setRoomNick(name, in: room)
                } catch {
                    self?.tell(Self.sentence(of: error))
                }
            }
        case .ban(let user, let reason):
            moderate(user, .ban, reason: reason, in: room, through: slash)
        case .kick(let user, let reason):
            moderate(user, .kick, reason: reason, in: room, through: slash)
        case .unban(let user, let reason):
            moderate(user, .unban, reason: reason, in: room, through: slash)
        case .join(let target):
            join(target, of: session)
        case .leave:
            confirmLeave(room, of: session)
        case .invalidArgument:
            break
        }
    }

    /// `/invite`: Invite People's backend, which answers at once for someone already in the room.
    private func invite(_ user: UserId, to room: RoomId, through inviter: any RoomInviting) {
        tasks.spawn { [weak self] in
            switch await inviter.invite(user, to: room) {
            case .invited: break
            case .alreadyMember: self?.tell(AppCopy.alreadyInRoom)
            case .failed(let failure): self?.tell(RoomAdminCopy.failure(failure))
            }
        }
    }

    /// `/ban`, `/kick` and `/unban`, recorded in the order they were typed: a refusal the store's rules give now (the
    /// composer carried the command out while they were unknown, or they changed since) is said in a sheet with the
    /// composer's sentence for it.
    private func moderate(_ user: UserId, _ moderation: Moderation, reason: UserText, in room: RoomId, through slash: RoomSlashCommands) {
        moderations.run { [weak self] in
            do throws(ModerationFailure) {
                try await slash.moderate(user, moderation, reason: reason, in: room)
            } catch {
                switch error {
                case .notPermitted(let refused, let denial):
                    self?.tell(SlashRefusal(command: refused.command, denial: denial, target: .user(user), names: NoMentionNames()).sentence)
                case .notRecorded(let failure):
                    Log.ui.error("a moderation could not be recorded: \(String(describing: failure), privacy: .public)")
                    self?.tell(RoomAdminCopy.failure(.storage))
                }
            }
        }
    }

    /// `/join`: a room address is resolved by the server first; a room the store shows joined opens at once, any other is
    /// joined through the address's servers and opens once the store records the join.
    private func join(_ target: JoinTarget, of session: AccountSession) {
        let links = session.surface.links
        let account = session.surface.key
        let access = session.capabilities.current.tokenAccess
        switch target {
        case .room(let room):
            joinAndShow(room, via: [], links: links, account: account, access: access)
        case .alias(let alias):
            tasks.spawn { [weak self] in
                switch await links.resolve(alias) {
                case .room(let room, let via):
                    self?.joinAndShow(room, via: via, links: links, account: account, access: access)
                case .unresolved:
                    self?.statistics.unresolvedLinks += 1
                    self?.tell(AppCopy.aliasUnknown)
                }
            }
        }
    }

    /// Shows `room` of `account`, joining it through `via` first unless the store already shows it joined; a refused
    /// join is said in a sheet, worded for the account's `access` (ES 1.4.7).
    private func joinAndShow(_ room: RoomId, via: [ServerName], links: RoomLinks, account: AccountKey, access: TokenAccess) {
        tasks.spawn { [weak self] in
            if case .notJoined = await links.membership(of: room) {
                switch await links.join(room, via: via, access: access) {
                case .joined: break
                case .refused(let refusal):
                    self?.tell(GuestCopy.joinRefusal(refusal))
                    return
                case .notRecorded:
                    self?.tell(RoomAdminCopy.failure(.storage))
                    return
                case .stoppedWaiting:
                    return
                }
            }
            self?.show(room, of: account, anchor: .liveEnd, thread: .main, record: .room(account, room))
        }
    }

    /// Says `message` in a sheet on the window.
    private func tell(_ message: String) {
        parts.prompts.inform(message, on: window)
    }

    /// What a failed `/myroomnick` says.
    private static func sentence(of failure: RoomNickFailure) -> String {
        switch failure {
        case .notJoined: AppCopy.roomNickNotJoined
        case .unreadable: AppCopy.roomNickUnreadable
        case .memberEventUnreadable: AppCopy.roomNickMemberEventUnreadable
        case .notRecorded: RoomAdminCopy.failure(.storage)
        }
    }
}

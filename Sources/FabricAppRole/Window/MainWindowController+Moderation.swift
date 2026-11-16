internal import AppKit
internal import FabricAccount
internal import FabricCore
internal import FabricPresentation
internal import FabricRichText
internal import FabricStore
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import os

/// Remove (Cancel Invitation for an invited person), Ban and Unban on a person (DESIGN 3.13.3's ⋯ menu, as Slack's member
/// menu offers "Remove from channel"): the
/// person page of the details' member list and the profile panel carry them. Each is offered only where the room's rules
/// let the account do it to that person now (`RoomCapabilities`, read with the open details: the account's level reaches
/// `kick` or `ban` and is above the person's), Remove and Ban to a joined, invited or knocking person and Unban to a
/// banned one; never shown disabled. Each asks first, with a reason field, then submits `sync.membership` on the room's
/// lane through the same path as `/kick`, `/ban` and `/unban`; a refusal is said in a message.
extension MainWindowController {
    /// The moderation items of `user`'s menu in `room`, for the account of `session`; none where the open details do not
    /// say the account may.
    func moderationItems(of user: UserId, name: String, in room: RoomId, session: AccountSession) -> [NSMenuItem] {
        guard user != session.surface.account.userId, let facts = details.facts, details.room == room else {
            return []
        }
        let capabilities = facts.capabilities
        var items: [NSMenuItem] = []
        switch details.memberships[user] {
        case .invite?:
            // Withdrawing an invitation is the same kick, said as what it does to an invited person (3.13.5).
            if capabilities.kick(user) == .allowed {
                items.append(
                    DetailsMenuItem(title: L10n.detailsCancelInvitation()) { [weak self] in
                        self?.askToModerate(user, .kick, name: name, in: room, invitation: true)
                    })
            }
            if capabilities.ban(user) == .allowed {
                items.append(DetailsMenuItem(title: L10n.detailsBanPerson()) { [weak self] in self?.askToModerate(user, .ban, name: name, in: room) })
            }
        case .join?, .knock?:
            if capabilities.kick(user) == .allowed {
                items.append(DetailsMenuItem(title: L10n.detailsRemovePerson()) { [weak self] in self?.askToModerate(user, .kick, name: name, in: room) })
            }
            if capabilities.ban(user) == .allowed {
                items.append(DetailsMenuItem(title: L10n.detailsBanPerson()) { [weak self] in self?.askToModerate(user, .ban, name: name, in: room) })
            }
        case .ban?:
            if capabilities.unban(user) == .allowed {
                items.append(DetailsMenuItem(title: L10n.detailsUnbanPerson()) { [weak self] in self?.askToModerate(user, .unban, name: name, in: room) })
            }
        case .leave?, .unknown?, nil:
            if capabilities.ban(user) == .allowed {
                items.append(DetailsMenuItem(title: L10n.detailsBanPerson()) { [weak self] in self?.askToModerate(user, .ban, name: name, in: room) })
            }
        }
        items.filter { $0.title != L10n.detailsUnbanPerson() }.forEach { $0.drawsAsDestructive() }
        return items
    }

    /// Reads `user`'s membership in `room` for their menu, once the page or panel that offers it opens.
    func readMembership(of user: UserId, in room: RoomId, session: AccountSession) {
        let readers = session.surface.readers
        session.ui.spawn { [weak self] _ in
            let read = try? await readers.read { snapshot throws(StoreFailure) in
                try MemberMembershipRead.membership(of: user, in: room, snapshot: snapshot)
            }.value
            guard let self, self.details.room == room else {
                return
            }
            self.details.memberships[user] = read ?? nil
        }
    }

    /// Asks the question of `moderation` with a reason field, then submits it; a kick of an `invitation` asks whether to
    /// cancel it.
    func askToModerate(_ user: UserId, _ moderation: Moderation, name: String, in room: RoomId, invitation: Bool = false) {
        guard let session else {
            return
        }
        // The reason travels in the person's membership event, which the server must read (DC 9.4's fifth named
        // exception): in a conversation that is or may be encrypted, the field says so.
        let reasonLine = Self.reasonLine(details.room == room ? details.facts?.encryption : nil)
        let question: Confirmation =
            switch moderation {
            case .kick where invitation:
                Confirmation(
                    message: L10n.moderationCancelInvitationQuestion(name: UserText(name)), detail: L10n.moderationCancelInvitationDetail(),
                    confirmTitle: L10n.moderationCancelInvitationConfirm(), destructive: true)
            case .kick:
                Confirmation(
                    message: L10n.moderationRemoveQuestion(name: UserText(name)), detail: L10n.moderationRemoveDetail(),
                    confirmTitle: L10n.moderationRemoveConfirm(), destructive: true, fieldLine: reasonLine)
            case .ban:
                Confirmation(
                    message: L10n.moderationBanQuestion(name: UserText(name)), detail: L10n.moderationBanDetail(),
                    confirmTitle: L10n.moderationBanConfirm(), destructive: true, fieldLine: reasonLine)
            case .unban:
                Confirmation(
                    message: L10n.moderationUnbanQuestion(name: UserText(name)), detail: L10n.moderationUnbanDetail(),
                    confirmTitle: L10n.moderationUnbanConfirm())
            }
        let surface = session.surface
        let ui = session.ui
        ui.askWithReason(question, on: window) { [weak self] answer in
            guard case .confirmed(let reason) = answer, let self else {
                return
            }
            let slash = RoomSlashCommands(user: surface.account.userId, commands: surface.commands, readers: surface.readers, settings: surface.forms.settings)
            self.moderations.run { [weak self] in
                do throws(ModerationFailure) {
                    try await slash.moderate(user, moderation, reason: UserText(reason), in: room)
                    self?.details.memberships[user] = moderation == .ban ? .ban : .leave
                } catch {
                    switch error {
                    case .notPermitted(let refused, let denial):
                        ui.inform(SlashRefusal(command: refused.command, denial: denial, target: .user(user), names: NoMentionNames()).sentence, on: self?.window)
                    case .notRecorded(let failure):
                        Log.ui.error("a moderation could not be recorded: \(cases: failure)")
                        ui.inform(RoomAdminCopy.failure(.storage), on: self?.window)
                    }
                }
            }
        }
    }

    /// The line under the reason field of Remove and Ban: "The reason is not encrypted." unless the conversation is known
    /// unencrypted (a conversation whose encryption is not known yet may be encrypted).
    package static func reasonLine(_ encryption: DetailsEncryption?) -> String {
        if case .unencrypted? = encryption {
            return ""
        }
        return L10n.moderationReasonNotEncrypted()
    }
}

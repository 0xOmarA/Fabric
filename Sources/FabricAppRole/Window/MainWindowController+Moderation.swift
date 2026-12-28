internal import AppKit
internal import FabricAPI
internal import FabricAccount
package import FabricCore
internal import FabricPresentation
internal import FabricRichText
internal import FabricStore
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import FabricWork
internal import os

/// The exact membership a details moderation action reads or changes.
nonisolated struct DetailsModerationSubject: Hashable, Sendable {
    /// The account performing the action.
    let account: AccountKey
    /// The conversation whose membership changes.
    let room: RoomId
    /// The member of that conversation.
    let user: UserId
}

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
        let subject = DetailsModerationSubject(account: session.surface.key, room: room, user: user)
        guard user != session.surface.account.userId, let facts = details.facts, details.room == room,
            details.account == subject.account, details.owner === session, !details.pendingModerations.contains(subject)
        else {
            return []
        }
        let capabilities = facts.capabilities
        var items: [NSMenuItem] = []
        switch membershipForModeration(subject) {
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

    /// The shown row is authoritative when present. A profile without a row uses its scoped store read.
    private func membershipForModeration(_ subject: DetailsModerationSubject) -> Membership? {
        let kind = details.feed?.shown?.groups.first { $0.members.contains { $0.id == subject.user } }?.kind
        return switch kind {
        case .joined?: .join
        case .invited?: .invite
        case .askedToJoin?: .knock
        case nil: details.memberships[subject]
        }
    }

    /// Reads `user`'s membership in `room` for their menu, once the page or panel that offers it opens.
    func readMembership(of user: UserId, in room: RoomId, session: AccountSession) {
        let readers = session.surface.readers
        let ticket = details.ticket
        let subject = DetailsModerationSubject(account: session.surface.key, room: room, user: user)
        session.ui.spawn { [weak self, weak session] _ in
            let read = try? await readers.read { snapshot throws(StoreFailure) in
                try MemberMembershipRead.membership(of: user, in: room, snapshot: snapshot)
            }.value
            guard let self, let session, self.details.room == room, self.details.account == subject.account,
                self.details.owner === session, self.details.ticket == ticket
            else {
                return
            }
            self.details.memberships[subject] = read
        }
    }

    /// Asks the question of `moderation` with a reason field, then submits it; a kick of an `invitation` asks whether to
    /// cancel it.
    func askToModerate(_ user: UserId, _ moderation: Moderation, name: String, in room: RoomId, invitation: Bool = false) {
        guard let session, details.room == room, details.account == session.surface.key, details.owner === session else {
            return
        }
        // The reason travels in the person's membership event, which the server must read (DC 9.4's fifth named
        // exception): in a conversation that is or may be encrypted, the field says so.
        let reasonLine = Self.reasonLine(details.facts?.encryption)
        let roomName = UserText(detailsName(of: room, facts: details.facts, in: session))
        let question = Self.question(moderation, user: user, name: UserText(name), room: roomName, invitation: invitation, reasonLine: reasonLine)
        let surface = session.surface
        let ui = session.ui
        ask(about: room, of: surface.key, details: true) { ui.askWithReason(question, on: detailsQuestionWindow, answer: $0) } answer: { [weak self] answer in
            guard case .confirmed(let reason) = answer, let self else {
                return
            }
            self.moderate(user, moderation, reason: UserText(reason), in: room, name: UserText(name), invitation: invitation)
        }
    }

    /// Submits `moderation` of `user` in `room` with `reason` on the room's lane, through the path `/kick`, `/ban` and
    /// `/unban` take: the one place every Remove, Ban and Unban of the window goes, the member menu's after its question
    /// and Room Settings' Banned People's Unban at once (3.18.8: an unban asks nothing). The rules are read from the
    /// store again first; a refusal, a failure to record it and the server's refusal once it answers are said, and a
    /// change the server refused is then taken off the room's lane (`FailedIntentDismissal`). A Settings row can hear
    /// whether the server took the change or the attempt ended without applying it.
    func moderate(
        _ user: UserId, _ moderation: Moderation, reason: UserText, in room: RoomId, name: UserText? = nil, invitation: Bool = false,
        started: (@MainActor () -> Void)? = nil, completed: (@MainActor (Bool) -> Void)? = nil
    ) {
        let person = name ?? UserText(user.rawValue)
        guard let session else {
            completed?(false)
            return
        }
        let surface = session.surface
        let ui = session.ui
        let follower = surface.admin.roomSettings.follower
        let dismissal = FailedIntentDismissal(owner: surface.owner)
        let landed = MemberMembershipLanded(moderation, of: user, in: room, account: surface.account.userId)
        let slash = RoomSlashCommands(user: surface.account.userId, commands: surface.commands, readers: surface.readers, settings: surface.forms.settings)
        let subject = DetailsModerationSubject(account: surface.key, room: room, user: user)
        guard details.pendingModerations.insert(subject).inserted else {
            completed?(false)
            return
        }
        started?()
        moderations.run { [weak self, weak session] in
            do throws(ModerationFailure) {
                let receipt = try await slash.moderate(user, moderation, reason: reason, in: room)
                guard ui.isLive else {
                    self?.details.pendingModerations.remove(subject)
                    completed?(false)
                    return
                }
                ui.spawn { [weak self, weak session] ui in
                    let intent = IntentID(receipt.id)
                    let result = await follower.end(of: intent, shownBy: landed)
                    self?.details.pendingModerations.remove(subject)
                    if let session, self?.details.owner === session, self?.details.room == room {
                        self?.readMembership(of: user, in: room, session: session)
                    }
                    if case .failed(let failure) = result {
                        let said = Self.refusalWords(moderation, of: person, invitation: invitation, because: Self.reason(of: failure))
                        ui.inform(said.title, detail: said.detail, on: self?.detailsQuestionWindow)
                        // Said once: the failed change leaves the room's lane, so it holds no later change of the room.
                        await dismissal.dismiss(intent)
                    }
                    completed?(result == .accepted)
                }
            } catch {
                self?.details.pendingModerations.remove(subject)
                switch error {
                case .notPermitted(let refused, let denial):
                    let reason = SlashRefusal(command: refused.command, denial: denial, target: .user(user), names: NoMentionNames()).sentence
                    let said = Self.refusalWords(moderation, of: person, invitation: invitation, because: reason + " " + L10n.moderationRefusedNextStep())
                    ui.inform(said.title, detail: said.detail, on: self?.detailsQuestionWindow)
                case .notRecorded(let failure):
                    Log.ui.error("a moderation could not be recorded: \(cases: failure)")
                    ui.inform(RoomAdminCopy.failure(.storage), on: self?.detailsQuestionWindow)
                }
                completed?(false)
            }
        }
    }

    /// The question asked before `moderation` of `name` in `room` (an `invitation` withdrawn by a kick), with the Reason
    /// field's `reasonLine` under the field of every question that takes a reason (DESIGN 3.13.3).
    package static func question(
        _ moderation: Moderation, user: UserId, name: UserText, room: UserText, invitation: Bool, reasonLine: String
    ) -> Confirmation {
        switch moderation {
        case .kick where invitation:
            Confirmation(
                message: L10n.moderationCancelInvitationQuestion(name: name, room: room), detail: L10n.moderationCancelInvitationDetail(),
                confirmTitle: L10n.moderationCancelInvitationConfirm(), destructive: true, fieldLine: reasonLine,
                cancelTitle: L10n.moderationKeepInvitation(), identifying: user)
        case .kick:
            Confirmation(
                message: L10n.moderationRemoveQuestion(name: name, room: room), detail: L10n.moderationRemoveDetail(),
                confirmTitle: L10n.moderationRemoveConfirm(), destructive: true, fieldLine: reasonLine, identifying: user)
        case .ban:
            Confirmation(
                message: L10n.moderationBanQuestion(name: name, room: room), detail: L10n.moderationBanDetail(),
                confirmTitle: L10n.moderationBanConfirm(), destructive: true, fieldLine: reasonLine, identifying: user)
        case .unban:
            Confirmation(
                message: L10n.moderationUnbanQuestion(name: name), detail: L10n.moderationUnbanDetail(),
                confirmTitle: L10n.moderationUnbanConfirm(), identifying: user)
        }
    }

    /// What a refused `moderation` of `person` says, as one sentence: the action and the person first, then `reason`, the
    /// server's or the rules' sentence, so the alert never shows a reason alone with nothing naming what was refused
    /// (C-425).
    package static func refusal(_ moderation: Moderation, of person: UserText, invitation: Bool, because reason: String) -> String {
        let words = refusalWords(moderation, of: person, invitation: invitation, because: reason)
        return words.title + " " + words.detail
    }

    /// The refusal's alert: the title names the action and the person ("Fabric couldn't ban Field Reviewer."), the detail
    /// under it is `reason` (C-425).
    package static func refusalWords(_ moderation: Moderation, of person: UserText, invitation: Bool, because reason: String) -> (title: String, detail: String) {
        let refused =
            switch moderation {
            case .kick where invitation: L10n.moderationRefusedCancelInvitation(name: person)
            case .kick: L10n.moderationRefusedRemove(name: person)
            case .ban: L10n.moderationRefusedBan(name: person)
            case .unban: L10n.moderationRefusedUnban(name: person)
            }
        return (refused, reason)
    }

    /// Why a moderation the server ended failed, with what to do next when the server refused it for permission: only
    /// someone allowed to moderate the conversation can do it (C-425).
    static func reason(of failure: RoomAdminFailure) -> String {
        let sentence = RoomAdminCopy.failure(failure)
        if case .connection(.refused(.forbidden)) = failure {
            return sentence + " " + L10n.moderationRefusedNextStep()
        }
        return sentence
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

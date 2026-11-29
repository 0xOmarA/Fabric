internal import AppKit
internal import FabricCore
internal import FabricJSON
internal import FabricPresentation
internal import FabricStore
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import FabricWork
internal import os

/// The Members tab's pending invitations by email (DESIGN 3.13.5; `third_party_invites.md`).
extension MainWindowController {
    /// Cancel Invitation… on a pending invitation by email: the question an invitation to a Matrix ID asks, Keep
    /// Invitation or Cancel Invitation, then the revocation (N28M-26: the same act was named Revoke here and asked
    /// nothing).
    func askToCancelInvitation(_ token: String, in room: RoomId, of session: AccountSession) {
        guard let members = details.sheet?.members, let name = members.cancellableInvitation(token), details.room == room, details.owner === session else {
            return
        }
        let roomName = UserText(detailsName(of: room, facts: details.facts, in: session))
        let question = Confirmation(
            message: L10n.moderationCancelInvitationQuestion(name: UserText(name), room: roomName), detail: L10n.moderationCancelInvitationDetail(),
            confirmTitle: L10n.moderationCancelInvitationConfirm(), destructive: true, cancelTitle: L10n.moderationKeepInvitation())
        let ui = session.ui
        ask(about: room, of: session.surface.key, details: true) { ui.confirm(question, on: detailsQuestionWindow, answer: $0) } answer: { [weak self, weak session] answer in
            guard case .confirmed = answer, let self, let session else {
                return
            }
            self.revokeInvitation(token, in: room, of: session)
        }
    }

    /// Cancelling a pending invitation by email: `m.room.third_party_invite` with the invitation's token as its state key
    /// and empty content, the revocation Fabric's member list and timeline read (`PendingThirdPartyInvites`), one state
    /// write on the room's lane. The originating row holds its action and its sheet speaks a refusal.
    func revokeInvitation(_ token: String, in room: RoomId, of session: AccountSession) {
        guard let members = details.sheet?.members, let name = members.beginRevokingInvitation(token) else { return }
        let commands = session.surface.commands
        let follower = IntentFollower(readers: session.surface.readers, feed: session.surface.feed)
        let ui = session.ui
        tasks.spawn { [weak self, weak members] in
            // A refusal says why and what to do, as Cancel Invitation's of an invitation to a Matrix ID does (N28M-26).
            let reason: String
            do {
                let write = SetStateCommand(room: room, eventType: try EventType("m.room.third_party_invite"), stateKey: StateKey(token), content: JSONObject())
                let receipt = try await commands.submit(try RoomCommands.command(write, lane: .serial(.room(room))))
                switch await follower.end(of: IntentID(receipt.id), shownBy: IntentStateOnly()) {
                case .accepted: return
                case .failed(let failure): reason = Self.reason(of: failure)
                default: reason = RoomAdminCopy.failure(.storage)
                }
            } catch {
                Log.ui.error("an invitation by email could not be revoked: \(cases: error)")
                reason = RoomAdminCopy.failure(.storage)
            }
            members?.endRevokingInvitation(token)
            let host = if let members, self?.details.sheet?.members === members { self?.detailsQuestionWindow } else { self?.window }
            ui.inform(L10n.moderationRefusedCancelInvitation(name: UserText(name)), detail: reason, on: host)
        }
    }
}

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
    /// Revoke on a pending invitation by email: `m.room.third_party_invite` with the invitation's token as its state key
    /// and empty content, the revocation Fabric's member list and timeline read (`PendingThirdPartyInvites`), one state
    /// write on the room's lane. The originating row holds its action and its sheet speaks a refusal.
    func revokeInvitation(_ token: String, in room: RoomId, of session: AccountSession) {
        guard let members = details.sheet?.members, let name = members.beginRevokingInvitation(token) else { return }
        let commands = session.surface.commands
        let follower = IntentFollower(readers: session.surface.readers, feed: session.surface.feed)
        let ui = session.ui
        tasks.spawn { [weak self, weak members] in
            do {
                let write = SetStateCommand(room: room, eventType: try EventType("m.room.third_party_invite"), stateKey: StateKey(token), content: JSONObject())
                let receipt = try await commands.submit(try RoomCommands.command(write, lane: .serial(.room(room))))
                if case .accepted = await follower.end(of: IntentID(receipt.id), shownBy: IntentStateOnly()) {
                    return
                }
            } catch {
                Log.ui.error("an invitation by email could not be revoked: \(cases: error)")
            }
            members?.endRevokingInvitation(token)
            let host = if let members, self?.details.sheet?.members === members { self?.detailsQuestionWindow } else { self?.window }
            ui.inform(L10n.detailsRevokeInviteFailed(name: UserText(name)), on: host)
        }
    }
}

internal import AppKit
internal import FabricAccount
internal import FabricCore
internal import FabricPresentation
internal import FabricRichText
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import os

/// Approve and Decline on the details' Asked to Join rows (the spec's knocking: a knock is answered by inviting the
/// person or by removing their request, a kick). The rows offer each only where the room's rules allow it
/// (`DetailsRequestAnswers`). Approve invites at once, as Add People does; Decline asks first, with an optional reason
/// the person is shown, then removes the request. A refusal or failure is said in a message.
extension MainWindowController {
    /// Approve: invites `user` to `room` through Add People's backend.
    func approveRequest(of user: UserId, in room: RoomId) {
        guard let session else {
            return
        }
        let inviter = session.surface.admin.inviter
        let ui = session.ui
        tasks.spawn { [weak self] in
            switch await inviter.invite(user, to: room) {
            case .invited, .invitedByEmail, .alreadyMember: break
            case .failed(let failure): ui.inform(RoomAdminCopy.failure(failure), on: self?.window)
            case .notInvitedByEmail(let refusal): ui.inform(RoomCopy.emailRefusal(refusal), on: self?.window)
            }
        }
    }

    /// Decline: asks first with a reason field, then removes `user`'s request to join `room`.
    func declineRequest(of user: UserId, in room: RoomId) {
        guard let session else {
            return
        }
        let name = details.feed?.shown?.groups.flatMap(\.members).first { $0.id == user }?.name ?? user.rawValue
        let question = Confirmation(
            message: L10n.detailsDeclineRequestQuestion(name: UserText(name)), detail: L10n.detailsDeclineRequestDetail(),
            confirmTitle: L10n.detailsDeclineRequest(), destructive: true)
        let surface = session.surface
        let ui = session.ui
        ask(about: room, of: surface.key, details: true) { ui.askWithReason(question, on: window, answer: $0) } answer: { [weak self] answer in
            guard case .confirmed(let reason) = answer, let self else {
                return
            }
            let slash = RoomSlashCommands(user: surface.account.userId, commands: surface.commands, readers: surface.readers, settings: surface.forms.settings)
            self.moderations.run { [weak self] in
                do throws(ModerationFailure) {
                    try await slash.moderate(user, .kick, reason: UserText(reason), in: room)
                } catch {
                    switch error {
                    case .notPermitted(let refused, let denial):
                        ui.inform(SlashRefusal(command: refused.command, denial: denial, target: .user(user), names: NoMentionNames()).sentence, on: self?.window)
                    case .notRecorded(let failure):
                        Log.ui.error("a declined request could not be recorded: \(cases: failure)")
                        ui.inform(RoomAdminCopy.failure(.storage), on: self?.window)
                    }
                }
            }
        }
    }
}

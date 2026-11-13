internal import AppKit
package import FabricCore
internal import FabricAccount
package import FabricAPI
internal import FabricPresentation
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import os

/// The room preview (DESIGN.md 3.15.3, 3.15.8): a room the account has not joined, opened from Browse Public Rooms'
/// View or from a link to the room, shows as a sheet on the window over the account's `RoomPreviewModel`, with Join or
/// Ask to Join as the account and the room allow.
extension MainWindowController {
    /// Whether the account of `session` may preview rooms it is not in.
    func mayPreview(in session: AccountSession) -> Bool {
        session.capabilities.availability(of: .preview) == .offered
    }

    /// Shows the preview of `target` for `session`'s account, read through `via` when the account's server knows nothing
    /// of the room, in place of the form shown before. Join joins through `via` and shows the conversation; Ask to Join
    /// sends the request with its message.
    package func presentRoomPreview(_ target: RoomOrAlias, via: [ServerName], in session: AccountSession) {
        let model = session.surface.makeRoomPreview()
        let offers = RoomPreviewOffers(
            mayJoin: session.capabilities.availability(of: .joinRoom) == .offered, mayKnock: session.capabilities.availability(of: .knock) == .offered)
        let page = RoomPreviewPageController(model: model, photos: session.avatars, offers: offers, placement: .window(CGSize(width: 640, height: 560)))
        page.close = { [weak self] in self?.closeForm() }
        page.join = { [weak self, weak session] preview in
            guard let self, let session else {
                return
            }
            self.closeForm()
            self.joinPreviewed(preview.summary.id, via: via, guests: preview.summary.guestsCanJoin, in: session)
        }
        page.askToJoin = { [weak self, weak session] preview, message in
            guard let self, let session else {
                return
            }
            self.closeForm()
            self.askToJoinPreviewed(preview.summary.id, via: via, message: message, in: session)
        }
        present(.roomPreview(model), titled: L10n.roomPreviewTitle(), in: session.ui, controller: page)
        model.open(target, via: via)
    }

    /// Joins the previewed `room` through `via` and shows it once the store records the join; a refusal is said, worded
    /// for the account's access.
    private func joinPreviewed(_ room: RoomId, via: [ServerName], guests: Bool, in session: AccountSession) {
        let links = session.surface.links
        let access = session.capabilities.current.tokenAccess
        let account = session.surface.key
        let known: KnownGuestAccess = guests ? .canJoin : .otherOrUnknown
        session.ui.spawn { [weak self] ui in
            switch await links.join(room, via: via, access: access, known: known) {
            case .joined:
                self?.show(room, of: account, anchor: .liveEnd, thread: .main, record: .room(account, room))
            case .refused(let refusal):
                ui.inform(GuestCopy.joinRefusal(refusal), on: self?.window)
            case .notRecorded:
                ui.inform(RoomAdminCopy.failure(.storage), on: self?.window)
            case .stoppedWaiting:
                break
            }
        }
    }

    /// Asks to join the previewed `room` through `via` with `message` as the request's reason (none when blank).
    private func askToJoinPreviewed(_ room: RoomId, via: [ServerName], message: String, in session: AccountSession) {
        let actions = session.actions
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        session.ui.spawn { [weak self] ui in
            do {
                try await actions.knock(room, via: via, reason: text.isEmpty ? .none : .stated(text))
            } catch {
                Log.ui.error("a request to join could not be recorded: \(String(describing: error), privacy: .public)")
                ui.inform(RoomAdminCopy.failure(.storage), on: self?.window)
            }
        }
    }
}

internal import AppKit
internal import FabricAccount
internal import FabricCore
internal import FabricPresentation
internal import FabricUI

/// The room forms Room Info and a profile open (ES 1.8.1): Invite, Report and the space explorer, FabricUI's forms over
/// the shown account's backends, each in a window of its own like New Room and Join Room.
extension MainWindowController {
    /// Room Info › Invite People: the invite form of `room`.
    func presentInvite(to room: RoomId) {
        guard let session else {
            return
        }
        let model = InviteModel(
            room: room, inviter: session.surface.admin.inviter, people: session.surface.admin.people(for: session.capabilities.current),
            hints: InviteHints(capabilities: session.capabilities.current, server: session.surface.account.userId.server), time: parts.time)
        present(.invite(model), controller: FormHosting.invite(model) { [weak self] in self?.closeForm() })
    }

    /// Room Info › Report Room and a profile's Report User: the report form of `target`.
    func presentReport(_ target: ReportTarget) {
        guard let session, offered(.report, in: session) else {
            return
        }
        let model = ReportModel(target: target, reporter: session.surface.admin.reporter, time: parts.time)
        present(.report(model), controller: FormHosting.report(model) { [weak self] in self?.closeForm() })
    }

    /// Room Info › Explore Space: the explorer of `space`, loading its first page.
    func presentSpaceExplorer(of space: RoomId) {
        guard let session, offered(.browseSpace, in: session) else {
            return
        }
        let model = SpaceExplorerModel(space: space, browser: session.surface.admin.spaces, time: parts.time)
        present(.spaceExplorer(model), controller: FormHosting.spaceExplorer(model) { [weak self] in self?.closeForm() })
        model.load()
    }

    /// Closes the form shown.
    func closeForm() {
        form?.window.close()
        form = nil
    }
}

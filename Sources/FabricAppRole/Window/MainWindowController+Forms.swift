internal import AppKit
internal import FabricAccount
internal import FabricCore
internal import FabricPresentation
internal import FabricSync
internal import FabricUI

/// The room forms Room Info and a profile open (ES 1.8.1): Invite, Report and the space explorer, FabricUI's forms over
/// the shown account's backends, each a sheet on the window like New Room and Join Room.
extension MainWindowController {
    /// Room Info › Invite People: Add People to `room`, titled with its name and join-rule glyph (a space's name alone),
    /// naming the account's server while its user directory is read (DESIGN.md 3.17.3).
    func presentInvite(to room: RoomId) {
        guard let session else {
            return
        }
        let server = session.surface.account.userId.server
        let model = InviteModel(
            room: room, inviter: session.surface.admin.inviter, people: session.surface.admin.people(for: session.capabilities.current),
            hints: InviteHints(capabilities: session.capabilities.current, server: server), time: parts.time)
        let title = inviteTitle(of: room, in: session)
        present(
            .invite(model), titled: title.map { "\(FormsCopy.addPeopleTo) \($0.name)" } ?? FormsCopy.addPeople, in: session.ui,
            controller: FormHosting.invite(model, title: title, server: server.rawValue) { [weak self] in self?.closeForm() })
    }

    /// What Add People's title names for `room`: a space's name from the rail; a room's name as the header names it, with
    /// the glyph of its join rule as the header read it (`lock` until then), or the list's row; nil when neither knows
    /// the room, and the sheet reads "Add People".
    func inviteTitle(of room: RoomId, in session: AccountSession) -> InviteTitle? {
        if let name = spaceName(of: room, in: session) {
            return InviteTitle(name: name, glyph: nil)
        }
        let facts = shownFacts?.room == room ? shownFacts : nil
        let glyph: SymbolName = facts?.header?.access == .anyone ? .number : .lock
        if let facts {
            return InviteTitle(name: conversationName(of: room, facts: facts, in: session), glyph: glyph)
        }
        guard let item = session.list.displayed.first(where: { $0.id == room }) else {
            return nil
        }
        return InviteTitle(name: RoomListText.title(item.title, locale: parts.locale), glyph: glyph)
    }

    /// The rail's name of the space `room`, nil when the rail shows no such space.
    func spaceName(of room: RoomId, in session: AccountSession) -> String? {
        session.rail.displayed.firstIndex { $0.id == room }.flatMap(session.rail.title(at:))
    }

    /// Room Info › Report Room and a profile's Report User: the report form of `target`.
    func presentReport(_ target: ReportTarget) {
        guard let session, offered(.report, in: session) else {
            return
        }
        let model = ReportModel(target: target, reporter: session.surface.admin.reporter, time: parts.time)
        present(.report(model), titled: RoomCopy.reportTitle, in: session.ui, controller: FormHosting.report(model) { [weak self] in self?.closeForm() })
    }

    /// Room Info › Explore Space: the explorer of `space`, loading its first page, titled with the space's name and its
    /// topic in the header's second row (DESIGN.md 3.16.3).
    func presentSpaceExplorer(of space: RoomId) {
        guard let session, offered(.browseSpace, in: session) else {
            return
        }
        let model = SpaceExplorerModel(space: space, browser: session.surface.admin.spaces, time: parts.time)
        let facts = shownFacts?.room == space ? shownFacts : nil
        let name = spaceName(of: space, in: session) ?? facts.map { conversationName(of: space, facts: $0, in: session) } ?? ""
        let controller = FormHosting.spaceExplorer(model, spaceName: name, topic: facts?.header?.topic) { [weak self] in self?.closeForm() }
        present(.spaceExplorer(model), titled: name.isEmpty ? FormsCopy.conversationsTitle : FormsCopy.conversationsIn(name), in: session.ui, controller: controller)
        model.load()
        if let page = controller as? SpaceBrowserPageController {
            offerRemoval(from: space, on: page, in: session)
        }
    }

    /// Closes the form shown: its sheet ends on the window it is on (also while it is still queued behind another of
    /// that window's sheets).
    func closeForm() {
        guard let shown = form else {
            return
        }
        form = nil
        shown.presentation.end()
        if let parent = shown.parent {
            AccountUIScope.end(shown.window, on: parent)
        }
        shown.window.close()
    }
}

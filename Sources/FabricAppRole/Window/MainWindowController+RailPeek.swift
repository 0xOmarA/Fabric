internal import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricUI

/// Slack's rail peek cards: the pointer resting on DMs or Home while another page shows peeks at that page's list in a
/// card beside the rail, the same list the page shows; a row chosen there opens the conversation on that page. Activity
/// is a page of cards, not a list, so it peeks at nothing.
extension MainWindowController {
    /// The pointer came onto `tab`'s item (`inside`) or left it.
    func railTabHovered(_ tab: RailTab, inside: Bool) {
        guard inside else {
            railPeek.leave(tab)
            return
        }
        guard let session, !shell.rail.isLocked, tab != .mentions, tab != session.railSelection.tab, let item = shell.rail.item(of: tab) else {
            railPeek.close()
            return
        }
        railPeek.rest(on: tab, item: item)
    }

    /// The list `tab`'s peek card shows: the DMs page's list, or Home's; its rows open on that page.
    func railPeekContent(for tab: RailTab) -> NSViewController? {
        guard let session, tab != .mentions else { return nil }
        let filter: RoomListFilter
        if tab == .directMessages {
            filter = .people
        } else if case .space = session.listView.home {
            filter = .all
        } else {
            filter = session.listView.home
        }
        session.peekOpen = { [weak self, weak session] room, origin in
            guard let self, let session, self.session === session else { return }
            self.chooseRailTab(tab)
            session.open(room, origin: origin)
        }
        session.peekOpenLink = { [weak self] link in
            guard let self else { return }
            self.chooseRailTab(.home)
            self.openSidebarLink(link)
        }
        return session.peekList(showing: filter)
    }
}

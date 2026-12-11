internal import AppKit
internal import FabricAPI
internal import FabricCore
internal import FabricPresentation
internal import FabricStrings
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
        session.prepareRailList(tab)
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
            session.openFromConversationList(room, origin: origin, fromPeek: true)
        }
        session.peekOpenLink = { [weak self] link in
            guard let self else { return }
            self.chooseRailTab(.home)
            self.openSidebarLink(link)
        }
        let list = session.peekList(showing: filter)
        list.sidebarPalette = tab == .home ? .homePeek(contrast: shell.options.options.contrast) : .workspace
        return list
    }

    /// The pointer came onto the account tile (`inside`) or left it: Slack's workspace switcher shows after the delay.
    func railAccountHovered(inside: Bool) {
        guard inside else {
            railPeek.leave(.account)
            return
        }
        guard session != nil, !shell.rail.isLocked, MenuCard.showing(in: window) == nil else {
            railPeek.close()
            return
        }
        railPeek.rest(on: .account, item: shell.rail.accountTile)
    }

    /// Slack's workspace switcher for the signed-in accounts: each one's tile, name and server, with the keys of its
    /// workspace slot while the slots switch accounts; choosing one switches the window, then Add account….
    func accountSwitcher() -> NSViewController? {
        guard let session else { return nil }
        let shown = session.surface.key
        let opened = openedSessions()
        let slots = usesAccountWorkspaces
        let entries = signedInAccounts.enumerated().map { index, row in
            let server = row.userId.server.rawValue
            let name = opened.first { $0.surface.key == row.key }?.ownName.map(MenuText.name) ?? row.userId.rawValue
            let key = row.key
            return AccountSwitcherEntry(
                tile: SpaceTileInitials.image(name: server, roomID: server, locale: parts.locale, side: MenuCard.personAvatar),
                name: name, server: Self.serverAddress(row.homeserver.url), keys: slots ? Self.slotKeys(index) : nil, isShown: row.key == shown
            ) { [weak self] in
                self?.switchToAccount(key)
            }
        }
        let card = AccountSwitcherCard(entries: entries, addTitle: L10n.cardAddAccount()) { [weak self] in
            self?.addAccountFromMenu(nil)
        }
        card.chosen = { [weak self] in
            self?.railPeek.close()
        }
        return card
    }

    /// The keys the View menu gives workspace slot `index + 1`, nil past the last slot.
    static func slotKeys(_ index: Int) -> String? {
        guard let slot = SpaceSlot(rawValue: index + 1) else { return nil }
        let item = NSMenuItem()
        applyShortcut(WindowShortcuts.space(slot), to: item)
        return MenuCardLayout.hint(of: item)
    }
}

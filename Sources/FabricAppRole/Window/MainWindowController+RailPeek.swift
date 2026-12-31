internal import AppKit
internal import FabricAPI
internal import FabricComponents
internal import FabricCore
internal import FabricPresentation
internal import FabricStrings
internal import FabricUI

/// Slack's rail peek cards: the pointer resting on DMs or Home while another page shows peeks at that page's list in a
/// card beside the rail, the same list the page shows; a row chosen there opens the conversation on that page. Activity
/// is a page of cards, not a list, so it peeks at nothing.
extension MainWindowController {
    /// When the split cannot show a sidebar, a rail press is the way to find
    /// a conversation. Do not open (and mark read) the first DM on the way.
    func browseCompactList(_ target: RailPeekTarget) -> Bool {
        // Activity covers the conversation. Looking through unread messages
        // must not open the room or restore the editor behind it.
        guard let session, session.ui.isLive, lockedSlots.state == .active,
            (target == .unreads && session.listView.tab == .mentions) ||
            split.splitView.bounds.width < MainSplitViewController.listMinimum + MainSplitViewController.contentMinimum
        else { return false }
        // In split Activity the notification list is still on screen.
        // Use its column so neither half a message nor a second selection
        // appears beside the temporary list.
        let feed = target == .unreads ? activityInbox?.activityFeed : nil
        let visibleFeed = feed.flatMap { !$0.isHiddenOrHasHiddenAncestor && !$0.listArea.isEmpty ? $0 : nil }
        let item: NSView? = switch target {
        case .space(let id): session.rail.tiles.first { $0.kind == .space(id) }
        case .unreads: visibleFeed ?? shell.rail.item(of: .home)
        case .tab(.mentions), .account: nil
        case .tab(let tab): shell.rail.item(of: tab)
        }
        guard let item else { return false }
        if railPeek.isBrowsing, railPeek.target == target {
            railPeek.close()
            return true
        }
        railPeek.browse(target, item: item)
        if let list = railPeek.popover?.content as? UnreadsListViewController {
            railPeek.popover?.panel?.makeFirstResponder(list.keyboardTarget)
        }
        if let panel = railPeek.popover?.panel, let owner = window as? ShellWindow {
            enableNavigation(in: panel, from: owner)
        }
        return railPeek.isBrowsing
    }

    /// Starting a new task should not require dismissing the list first.
    /// Leave editing and conversation commands with the control that has focus.
    private func enableNavigation(in panel: CardPopoverPanel, from owner: ShellWindow) {
        for command in [
            NavigationShortcuts.switcher, SearchCallFileShortcuts.search, NavigationShortcuts.people, WindowShortcuts.newMessage,
            WindowShortcuts.messagesScope, WindowShortcuts.peopleFilter, WindowShortcuts.activityInbox, WindowShortcuts.threads,
            NavigationShortcuts.allUnreads,
        ] {
            let id = command.id
            panel.shortcuts.register(command, isEnabled: { [weak owner] in
                guard let owner, !owner.isUnderSheet, !owner.isComposing else { return false }
                return owner.shortcuts.canPerform(id)
            }, repetition: .singlePress) { [weak self, weak panel, weak owner] in
                guard let self, let panel, let owner, railPeek.popover?.panel === panel else { return }
                if id == NavigationShortcuts.allUnreads.id, railPeek.target == .unreads {
                    if let list = railPeek.popover?.content as? UnreadsListViewController { panel.makeFirstResponder(list.keyboardTarget) }
                    return
                }
                railPeek.close()
                owner.shortcuts.perform(id)
            }
        }
    }

    /// The pointer came onto `tab`'s item (`inside`) or left it.
    func railTabHovered(_ tab: RailTab, inside: Bool) {
        guard !railPeek.isBrowsing else { return }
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
    func railPeekContent(for tab: RailTab, space: RoomId? = nil) -> NSViewController? {
        guard let session, tab != .mentions else { return nil }
        let filter: RoomListFilter
        if let space {
            filter = .space(space)
        } else if tab == .directMessages {
            filter = .people
        } else if case .space = session.listView.home {
            filter = .all
        } else {
            filter = session.listView.home
        }
        weak var source: RoomListViewController?
        let commit: @MainActor () -> AccountSession? = { [weak self, weak session] in
            guard let self, let session, self.session === session, session.ui.isLive, self.lockedSlots.state == .active,
                  let source, self.railPeek.popover?.content === source else { return nil }
            self.railPeek.close()
            if let space {
                guard session.rail.displayed.contains(where: { $0.id == space }) else { return nil }
                session.chooseScope(filter, restoringConversation: false)
            } else {
                session.chooseView(tab, restoringConversation: false)
            }
            return session
        }
        let list = session.peekList(showing: filter) { room, origin in
            commit()?.openFromConversationList(room, origin: origin, fromPeek: true)
        }
        source = list
        list.resumeDraft = { [weak self] room in
            if let session = commit() { self?.resumeSidebarDraft(in: room, session: session) }
        }
        list.openLink = { [weak self] link in
            if commit() != nil { self?.openSidebarLink(link) }
        }
        list.rowMenu = { [weak self, weak list, weak session] row in
            guard let self, let list, let session, self.session === session else { return nil }
            return self.sidebarMenu(for: row, in: list)
        }
        list.exploreUnjoined = { [weak self, weak session] id in
            guard let self, let session, self.offered(.browseSpace, in: session) else { return nil }
            return { [weak self] in
                if commit() != nil { self?.presentSpaceExplorer(of: id) }
            }
        }
        list.sidebarPalette = tab == .home ? .homePeek(contrast: shell.options.options.contrast) : .workspace
        list.header.newMessage.target = self
        list.header.newMessage.action = #selector(writeFromRail)
        list.searchAccount = { [weak self, weak session] text in
            guard let self, let session, self.session === session else { return }
            self.railPeek.close()
            session.list.searchAccount?(text)
        }
        return list
    }

    /// The card has its own responder chain, so route the action to the
    /// window that opened it before presenting the recipient picker.
    @objc private func writeFromRail() {
        railPeek.close()
        perform(.newMessage)
    }

    /// The pointer came onto the account tile (`inside`) or left it: Slack's workspace switcher shows after the delay.
    func railAccountHovered(inside: Bool) {
        guard !railPeek.isBrowsing else { return }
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
        let captions = accountCaptions
        let slots = usesAccountWorkspaces
        let entries = signedInAccounts.enumerated().map { index, row in
            let server = row.userId.server.rawValue
            let caption = captions[index]
            let address = caption.handle == nil ? Self.serverAddress(row.homeserver.url) : caption.address
            let key = row.key
            return AccountSwitcherEntry(
                tile: SpaceTileInitials.image(name: server, roomID: server, locale: parts.locale, side: MenuCard.personAvatar),
                name: caption.name, server: address, keys: slots ? Self.slotKeys(index) : nil, isShown: row.key == shown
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

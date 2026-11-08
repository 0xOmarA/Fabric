package import AppKit
internal import FabricAccount
internal import FabricCore
internal import FabricNotify
internal import FabricPresentation
internal import FabricProtocol
internal import FabricRuntime
internal import FabricStore
internal import FabricStrings
internal import FabricSync
package import FabricUI
internal import FabricVoIP
internal import os

/// The window shell's state (DESIGN.md 3.3, 3.29, CR-W14-24): the title, the chip and the toolbar follow the shown
/// conversation, and the Conversation and Help menus ask the window, as they open, which gated items to draw.
///
/// The shown conversation's facts (the account's membership, the room's tags, the placing fact, the notification
/// setting) are read from the store when a conversation is shown and again at every commit of the account's feed while
/// it stays shown, so a tag set on another device or a member joining flips the items after the sync that brings it.
extension MainWindowController: MenuBarFacts {
    /// How `item` appears, by the rules of 3.29 over the window's facts and the registered responders' answers.
    package func appearance(of item: MenuBarItem) -> MenuItemAppearance {
        let router = router
        return menuRules.appearance(of: item) { action in router.presence(of: action) }
    }

    /// The rules over the window's facts now.
    package var menuRules: ConversationMenuRules {
        ConversationMenuRules(facts: menuFacts)
    }

    /// The window's facts now.
    package var menuFacts: WindowMenuFacts {
        let router = router
        return WindowMenuFacts(
            capabilities: session?.capabilities.current ?? .member, conversation: conversation, calls: callActivity, connection: .online,
            registered: { action in router.isRegistered(action) })
    }

    /// The account's calls as 3.29's call states read them.
    package var callActivity: AccountCallActivity {
        guard let session else {
            return .none
        }
        let shown = session.shownRoom
        if let room = shown, let call = session.calls.live[room] {
            switch call.phase.activity {
            case .waiting: return .inThisConversation(.ringingForUser(.mayAnswer))
            case .active: return .inThisConversation(.underWay)
            case .finished: break
            }
        }
        let elsewhere = session.calls.live.contains { room, snapshot in room != shown && snapshot.phase.activity != .finished }
        return elsewhere ? .elsewhere : .none
    }

    /// Starts following the shown conversation's facts (or stops, with none shown), and brings the shell up to date.
    func followShownConversation() {
        conversationWatch = nil
        guard let session, let room = session.shownRoom else {
            conversation = .none
            refreshShell()
            return
        }
        conversation = .none
        headerFacts = nil
        conversationWatch = ConversationWatch(session: session, room: room) { [weak self, weak session] facts in
            guard let self, let session, self.session === session, session.shownRoom == room else {
                return
            }
            self.conversation = facts.menu
            self.headerFacts = facts.header
            self.statistics.conversationReads += 1
            self.refreshShell()
        }
        refreshShell()
    }

    /// The window's title, the conversation header and the toolbar for what the window shows now (3.3.1, 3.3.2, C35).
    func refreshShell() {
        guard let window else {
            return
        }
        let call: InCallItem = session?.calls.hasActiveCall == true ? .live(L10n.toolbarInCall()) : .none
        if case .hidden = toolbar.state {
        } else {
            toolbar.apply(.shown(call: call))
        }
        toolbar.history(
            ToolbarNavigation(back: history.canStep(.back) ? .enabled : .disabled, forward: history.canStep(.forward) ? .enabled : .disabled))
        guard let session, let room = session.shownRoom else {
            window.title = AppCopy.windowTitle
            conversationCard.showsHeader = false
            return
        }
        let name = conversationName(of: room, in: session)
        window.title = name
        header.show(headerContent(name: name, room: room, in: session))
        conversationCard.showsHeader = true
    }

    /// The header's parts for the shown conversation, from the list's row and the facts read so far.
    private func headerContent(name: String, room: RoomId, in session: AccountSession) -> ConversationHeaderContent {
        let item = session.list.displayed.first { $0.id == room }
        let me = session.surface.account.userId
        let facts = headerFacts
        let kind: HeaderKind
        if item?.directness == .direct, let peer = facts?.joinedMembers.first(where: { $0 != me }) {
            kind = .person(.personMonogram(userID: peer.rawValue, name: name))
        } else {
            kind = facts?.access == .anyone ? .publicRoom : .privateRoom
        }
        let joined: Bool
        let star: HeaderStar
        let alerts: HeaderAlerts
        switch conversation {
        case .joined(let joinedFacts):
            joined = true
            star = session.capabilities.current.availability(of: .tagRoom) == .offered ? (joinedFacts.tags.contains(.favourite) ? .on : .off) : .absent
            switch joinedFacts.alerts {
            case .read(.muted): alerts = .hidden
            case .read(.alerting), .loading: alerts = session.capabilities.current.availability(of: .setRoomNotificationLevel) == .offered ? .alerting : .absent
            }
        case .held:
            joined = false
            star = .absent
            alerts = .absent
        case .invited, .none:
            joined = false
            star = .absent
            alerts = .absent
        }
        let members: HeaderMembers?
        if case .person = kind {
            members = nil
        } else if let facts, joined {
            members = HeaderMembers(faces: facts.joinedMembers.prefix(3).map { .personMonogram(userID: $0.rawValue, name: nil) }, count: facts.joinedMembers.count)
        } else {
            members = nil
        }
        let tabs: HeaderTabs
        switch conversation {
        case .joined, .held: tabs = .all
        case .invited, .none: tabs = .messagesOnly
        }
        return ConversationHeaderContent(
            name: name, kind: kind, star: star, notEncrypted: facts?.encryption == .notEncrypted, topic: facts?.topic, members: members, alerts: alerts,
            tabs: tabs)
    }

    /// Gives the rail its menus and its tabs their filters, and the header its menu: the Conversation menu's items
    /// ([D54], `headerMenuMatchesTheConversationMenu`).
    func configureRail() {
        header.headerMenu = { [weak self] in
            guard let self, let conversation = self.menuBar.menu(.conversation) else {
                return nil
            }
            self.menuBar.menuNeedsUpdate(conversation)
            return conversation.copy() as? NSMenu
        }
        let rail = shell.rail
        rail.onTab = { [weak self] tab in
            self?.chooseRailTab(tab)
        }
        rail.createMenu = {
            let menu = NSMenu()
            let items: [(String, SymbolName, FabricMenuAction, String)] = [
                (L10n.menuNewMessage(), .squareAndPencil, .newMessage, "n"), (L10n.menuNewGroupOrRoom(), .person2, .newGroupOrRoom, "N"),
                (L10n.menuCreateSpace(), .squareGrid2x2, .createSpace, ""), (L10n.menuBrowsePublicRooms(), .globe, .browsePublicRooms, "j"),
            ]
            for (title, symbol, action, key) in items {
                let item = NSMenuItem(title: title, action: action.selector, keyEquivalent: key)
                item.image = FabricSymbol.image(SymbolUse(symbol, 13.5))
                menu.addItem(item)
            }
            return menu
        }
        rail.profileMenu = { [weak self] in
            let menu = NSMenu()
            let settings = NSMenuItem(title: L10n.menuSettings(), action: FabricMenuAction.openSettings.selector, keyEquivalent: ",")
            menu.addItem(settings)
            _ = self
            return menu
        }
    }

    /// Shows `session`'s account on the rail and its spaces in the rail's space region.
    func showRail(of session: AccountSession) {
        let user = session.surface.account.userId
        shell.rail.show(account: RailAccount(user: user.rawValue, server: user.server.rawValue, displayName: nil, locale: parts.locale))
        let spaces = session.rail
        shell.rail.showSpaces(spaces.view)
        shell.rail.hasSpaces = !spaces.displayed.isEmpty
        spaces.spacesChanged = { [weak self] any in
            self?.shell.rail.hasSpaces = any
        }
        toolbar.searchPlaceholder(server: user.server.rawValue)
    }

    /// A rail tab chose the list's view (3.5.1): Home shows its scope and filter as they were when another view was
    /// chosen (3.5.6), or every conversation when chosen while shown; DMs the people; Mentions has no view of its own
    /// until W14.4's.
    private func chooseRailTab(_ tab: RailTab) {
        guard let session else {
            return
        }
        let next = session.listView.choose(tab, showing: session.listModel.filter)
        if next != session.listModel.filter {
            session.listModel.setFilter(next)
        }
    }

    /// The name the list shows for `room`, or its ID until the list has it.
    private func conversationName(of room: RoomId, in session: AccountSession) -> String {
        guard let item = session.list.displayed.first(where: { $0.id == room }) else {
            return room.rawValue
        }
        return RoomListText.title(item.title, locale: parts.locale)
    }

    /// The answers of keys whose item is hidden or disabled (3.29): ⌥⌘M for a guest with a joined conversation shown
    /// explains that guest accounts can't change alerts and sends nothing; every other such key beeps.
    package func answerHiddenKey(_ event: NSEvent) -> KeyEquivalentAnswer {
        guard let action = Self.gatedAction(of: event) else {
            return .notHandled
        }
        let rules = menuRules
        let shown = appearance(of: .action(action)) != .absent
        let command = MenuCommandResponder.command(for: action, sender: nil)
        if shown, let command, canPerform(command) {
            return .notHandled
        }
        if shown, command == nil, router.isRegistered(action) {
            return .notHandled
        }
        if action == .toggleAlerts, !shown, case .joined = rules.facts.conversation,
            rules.facts.capabilities.availability(of: .setRoomNotificationLevel) == .needsFullAccount
        {
            statistics.fullAccountExplanations += 1
            parts.prompts.inform(L10n.guestAlertsExplanation(), on: window)
            return .handled
        }
        statistics.beeps += 1
        if case .onScreen = parts.presentation {
            NSSound.beep()
        }
        return .handled
    }

    /// The gated action whose key `event` is: ⌥⌘M (Hide Alerts) or ⇧⌘T (Jump to Date…).
    private static func gatedAction(of event: NSEvent) -> FabricMenuAction? {
        guard event.type == .keyDown, let characters = event.charactersIgnoringModifiers?.lowercased() else {
            return nil
        }
        let modifiers = MenuModifiers(event.modifierFlags)
        switch (characters, modifiers) {
        case ("m", [.command, .option]): return .toggleAlerts
        case ("t", [.command, .shift]): return .jumpToDate
        default: return nil
        }
    }

    /// The toolbar's Join: answers the call ringing for the user, or brings the call window forward.
    func pressJoin() {
        guard let session, let room = session.shownRoom, let call = session.calls.live[room] else {
            return
        }
        switch menuRules.callItem {
        case .join(let join) where join.enablement == .enabled:
            let calls = session.calls
            switch join.purpose {
            case .answer:
                tasks.spawn {
                    await calls.handle(.answer, call: call.call.call, in: room)
                }
            case .showCall:
                calls.reopenWindow(preferring: room)
            }
        case .join, .menu, .hidden:
            return
        }
    }

    /// Conversation › Pin or Unpin on the shown conversation.
    func togglePin() {
        guard let session, let room = session.shownRoom, case .joined(let facts) = conversation else {
            return
        }
        let actions = session.actions
        let pinned = facts.tags.contains(.favourite)
        let readers = session.surface.readers
        let favourites = session.list.displayed.filter { $0.section == .favourites && $0.id != room }.map(\.id)
        tasks.spawn {
            do {
                if pinned {
                    try await actions.unpin(room)
                    return
                }
                let orders = try await readers.read { snapshot throws(StoreFailure) in
                    try ConversationMenuReads.orders(under: .favourite, of: favourites, in: snapshot)
                }.value
                switch PinOrder.appending(after: orders) {
                case .order(let order): try await actions.pin(room, order: order)
                case .renumber: Log.ui.notice("a pin waits for the pinned rooms to be given fresh orders")
                }
            } catch {
                Log.ui.error("a pin could not be recorded: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Conversation › Move to Low Priority or Remove from Low Priority on the shown conversation.
    func toggleLowPriority() {
        guard let session, let room = session.shownRoom, case .joined(let facts) = conversation else {
            return
        }
        let actions = session.actions
        let low = facts.tags.contains(.lowPriority)
        tasks.spawn {
            do {
                if low {
                    try await actions.removeFromLowPriority(room)
                } else {
                    try await actions.moveToLowPriority(room)
                }
            } catch {
                Log.ui.error("a low priority change could not be recorded: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Conversation › Hide Alerts or Show Alerts on the shown conversation, through the per-room notification edit.
    func toggleAlerts() {
        guard let session, let room = session.shownRoom, case .joined(let facts) = conversation, case .read(let setting) = facts.alerts else {
            return
        }
        let alerts = session.alerts
        let choice: RoomNotificationSetting =
            switch setting {
            case .muted: .defaultSetting
            case .alerting: .mute
            }
        tasks.spawn {
            if case .failed(let failure) = await alerts.apply(.rule(.room(room, choice))) {
                Log.ui.error("an alerts change could not be recorded: \(String(describing: failure), privacy: .public)")
            }
        }
    }

    /// View › Show Details: opens or closes the right card over the shown conversation.
    func toggleDetails() {
        let shown = !split.isRightCardShown
        if shown, session?.shownRoom != nil, inspector.content.room == nil {
            showRoomInfo()
            return
        }
        split.showRightCard(shown)
    }
}

/// Follows one conversation's menu facts while it is shown: reads them once and again at every commit of the account's
/// feed, handing each reading that differs from the last to `changed`.
@MainActor
final class ConversationWatch {
    /// The reads.
    private let tasks = ModelTasks()

    /// Follows `room` of `session`.
    init(session: AccountSession, room: RoomId, changed: @escaping @MainActor (ShownConversationFacts) -> Void) {
        let commits = session.surface.feed.subscribeToEveryCommit()
        let readers = session.surface.readers
        let user = session.surface.account.userId
        tasks.spawn {
            var last: ShownConversationFacts?
            repeat {
                _ = commits.drain()
                let facts = await Self.read(room, of: user, readers: readers)
                if facts != last {
                    last = facts
                    changed(facts)
                }
            } while await Self.next(commits)
        }
    }

    /// Waits for the next commit; false once the feed ends.
    private static func next(_ subscription: ChangeSubscription) async -> Bool {
        var iterator = subscription.wakeups.makeAsyncIterator()
        return await iterator.next() != nil
    }

    /// The conversation's facts in one snapshot; an unreadable store reads as no conversation.
    nonisolated static func read(_ room: RoomId, of user: UserId, readers: ReaderPool) async -> ShownConversationFacts {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> ShownConversationFacts in
                let header = try ConversationMenuReads.header(of: room, for: user, in: snapshot)
                let membership = try RoomFacts(account: user).ownMembership(of: room, in: snapshot)
                switch membership {
                case .known(.invited): return ShownConversationFacts(menu: .invited, header: header)
                case .known(.left), .known(.banned): return ShownConversationFacts(menu: .held, header: header)
                case .known(.joined): break
                default: return ShownConversationFacts(menu: .none, header: header)
                }
                let tags = try ConversationMenuReads.tags(of: room, in: snapshot)
                let placing = try ConversationMenuReads.callPlacing(by: user, in: room, in: snapshot)
                let setting: AlertsSetting = try NotificationRulesReading.roomSetting(of: room, account: user, in: snapshot) == .mute ? .muted : .alerting
                return ShownConversationFacts(menu: .joined(JoinedConversationFacts(tags: tags, placing: placing, alerts: .read(setting))), header: header)
            }.value
        } catch {
            Log.ui.error("the shown conversation's facts could not be read: \(String(describing: error), privacy: .public)")
            return ShownConversationFacts(menu: .none, header: nil)
        }
    }
}

/// What the shell reads of the shown conversation: the menu's facts and the header's.
nonisolated struct ShownConversationFacts: Sendable, Equatable {
    /// The Conversation menu's facts.
    let menu: MenuConversation
    /// The header's facts, unless the store could not be read.
    let header: StoredHeaderFacts?
}

/// The conversation card's header slot: the conversation header [C35] as a controller.
final class HeaderSlotController: NSViewController {
    /// The header.
    private let header: ConversationHeaderView

    /// A slot holding `header`.
    init(header: ConversationHeaderView) {
        self.header = header
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The header is the view.
    override func loadView() {
        view = header
    }
}

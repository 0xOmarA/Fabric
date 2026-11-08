package import AppKit
package import FabricAccount
internal import FabricAPI
package import FabricCore
internal import FabricNotify
internal import FabricPresentation
internal import FabricProtocol
internal import FabricRuntime
package import FabricStore
internal import FabricStrings
package import FabricSync
package import FabricUI
internal import FabricJSON
internal import FabricVoIP
internal import os

/// The window shell's state (DESIGN.md 3.3, 3.29, CR-W14-24): the title, the conversation header and the toolbar follow
/// the shown conversation, and the Conversation and Help menus ask the window, as they open, which gated items to draw.
///
/// The shown conversation's facts (its name, the account's membership, the room's tags, the placing fact, the
/// notification setting, the header's facts) are read from the store in one snapshot when a conversation is shown and
/// again at every commit of the account's feed while it stays shown, so a rename, a tag set on another device or a member
/// joining shows after the sync that brings it. The header and the title change only once the new conversation's facts
/// are read, all at once, so no part of the header appears late and the title row never moves (3.7.3).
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

    /// The account's calls as 3.29's call states read them; a call ringing for the user reads the room's answering fact
    /// (3.25.5's second row) as the ring mirror does, so where the room refuses `m.call.answer` the header shows no Join.
    package var callActivity: AccountCallActivity {
        guard let session else {
            return .none
        }
        let shown = session.shownRoom
        if let room = shown, let call = session.calls.live[room] {
            switch call.phase.activity {
            case .waiting:
                let refused = session.calls.coordinator.roomFacts(of: room)?.answering == false
                return .inThisConversation(.ringingForUser(refused ? .mayNotAnswer : .mayAnswer))
            case .active: return .inThisConversation(.underWay)
            case .finished: break
            }
        }
        let elsewhere = session.calls.live.contains { room, snapshot in room != shown && snapshot.phase.activity != .finished }
        return elsewhere ? .elsewhere : .none
    }

    /// The in-call item and the call capsule for the account's calls now (3.25.2), and the header's call button when its
    /// state changed: the coordinator calls this after every change of its surfaces, each second of a connected call's
    /// duration included, so the rest of the shell is not redrawn every second.
    func refreshCallSurfaces() {
        applyCallSurfaces()
        if let shown = shownCallItem, shown != menuRules.callItem {
            refreshShell()
        }
    }

    /// Shows the in-call item and the call capsule for the account's calls now.
    private func applyCallSurfaces() {
        let calls = session?.calls
        let item: InCallItem = calls?.coordinator.inCallItem.map(InCallItem.shown) ?? .none
        if case .hidden = toolbar.state {
        } else {
            toolbar.apply(.shown(call: item))
        }
        let coordinator = calls?.coordinator
        pane.showCallCapsule(coordinator?.capsule) { [weak coordinator] control in
            coordinator?.capsulePressed(control)
        }
    }

    /// The header's call button as the shell last drew it.
    var shownCallItem: CallToolbarItem? {
        header.content?.call
    }

    /// Where the ring mirror sits (3.25.3): a child panel of this window at the foot of the list pane, 8 pt after the rail
    /// and 8 pt above the list pane's bottom edge (also while the list pane is collapsed), while the window is open, not
    /// minimised and on the active Space; otherwise the screen's bottom trailing corner.
    func ringAnchor() -> RingMirrorAnchor {
        guard let window, !window.isMiniaturized else {
            return .screen
        }
        if case .onScreen = parts.presentation, !window.isVisible || !window.isOnActiveSpace {
            return .screen
        }
        shell.view.layoutSubtreeIfNeeded()
        let rail = shell.rail.convert(shell.rail.bounds, to: nil)
        let split = shell.split.view.convert(shell.split.view.bounds, to: nil)
        return .window(window, origin: RingMirrorAnchor.listPaneFoot(railTrailing: rail.maxX, footerTop: split.minY))
    }

    /// The header's facts of the shown conversation, once read.
    package var headerFacts: StoredHeaderFacts? {
        guard let shownFacts, shownFacts.room == session?.shownRoom else {
            return nil
        }
        return shownFacts.header
    }

    /// Starts following the shown conversation's facts (or stops, with none shown), and brings the shell up to date.
    /// The menu's facts are cleared at once, so no item acts on the conversation shown before with its facts; the header
    /// and the title keep what they show until the new conversation's facts are read.
    func followShownConversation() {
        conversationWatch = nil
        closeThreadOutsideShownRoom()
        conversation = .none
        guard let session, let room = session.shownRoom else {
            shownFacts = nil
            refreshShell()
            return
        }
        if shownFacts?.room != room {
            toolbar.scopeSearch(.account)
        }
        conversationWatch = ConversationWatch(session: session, room: room) { [weak self, weak session] facts in
            guard let self, let session, self.session === session, session.shownRoom == room else {
                return
            }
            self.conversation = facts.menu
            self.shownFacts = facts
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
        applyCallSurfaces()
        toolbar.history(
            ToolbarNavigation(back: history.canStep(.back) ? .enabled : .disabled, forward: history.canStep(.forward) ? .enabled : .disabled))
        guard let session, let room = session.shownRoom else {
            window.title = AppCopy.windowTitle
            conversationCard.showsHeader = false
            return
        }
        guard let facts = shownFacts, facts.room == room else {
            return
        }
        let name = conversationName(of: room, facts: facts, in: session)
        window.title = name
        header.show(
            Self.headerContent(
                name: name, room: room, me: session.surface.account.userId, facts: facts, capabilities: session.capabilities.current,
                call: menuRules.callItem))
        conversationCard.showsHeader = true
    }

    /// The header's parts for a conversation `room` named `name`, as `facts` read it, for the account `me` with
    /// `capabilities` (3.7.4's states), its call split button in `call`.
    ///
    /// - The kind follows the join rule, never encryption; a one-to-one conversation shows the person's avatar.
    /// - The star, the bell, the facepile, Find, the details and all four tabs follow the membership: joined shows them
    ///   (the star and the bell where the account may tag rooms and set alerts); held keeps the facepile, Find, the
    ///   details and the tabs; an invite or a preview shows the name as plain text and the Messages tab only.
    /// - The facepile's faces are the first three joined members, the user left out while three others exist, and its
    ///   count is the room's joined count.
    /// - The call split button follows `call`, 3.29's placing fact (exactly two joined members, the power to send the
    ///   invite, `placeCall`), not the room's directness.
    package static func headerContent(
        name: String, room: RoomId, me: UserId, facts: ShownConversationFacts, capabilities: AccountCapabilities, call: CallToolbarItem
    ) -> ConversationHeaderContent {
        let stored = facts.header
        let joinedMembers = stored?.joinedMembers ?? []
        let peer = joinedMembers.first { $0 != me }
        let isDirect = facts.directness == .direct && peer != nil && joinedMembers.count <= 2
        let kind: HeaderKind
        if isDirect, let peer {
            kind = .person(.personMonogram(userID: peer.rawValue, name: name))
        } else {
            kind = stored?.access == .anyone ? .publicRoom : .privateRoom
        }
        let star: HeaderStar
        let alerts: HeaderAlerts
        let present: Bool
        switch facts.menu {
        case .joined(let joined):
            present = true
            star = capabilities.availability(of: .tagRoom) == .offered ? (joined.tags.contains(.favourite) ? .on : .off) : .absent
            let mayAlert = capabilities.availability(of: .setRoomNotificationLevel) == .offered
            switch joined.alerts {
            case .read(.muted): alerts = mayAlert ? .hidden : .absent
            case .read(.alerting), .loading: alerts = mayAlert ? .alerting : .absent
            }
        case .held:
            present = true
            star = .absent
            alerts = .absent
        case .invited, .none:
            present = false
            star = .absent
            alerts = .absent
        }
        let members: HeaderMembers?
        if isDirect || !present {
            members = nil
        } else if let stored {
            let others = joinedMembers.filter { $0 != me }
            let faces = others.count >= 3 ? Array(others.prefix(3)) : Array(joinedMembers.prefix(3))
            members = HeaderMembers(faces: faces.map { .personMonogram(userID: $0.rawValue, name: nil) }, count: stored.joinedCount)
        } else {
            members = nil
        }
        return ConversationHeaderContent(
            name: name, kind: kind, star: star, notEncrypted: stored?.encryption == .notEncrypted, topic: stored?.topic, members: members,
            alerts: alerts, tabs: present ? .all : .messagesOnly, conversation: room.rawValue, details: present ? .offered : .none, find: present,
            call: call, callPeer: isDirect ? name : peer?.rawValue)
    }

    /// The name of `room`: its summary's display name as the list formats it, else the list's row, else its ID.
    private func conversationName(of room: RoomId, facts: ShownConversationFacts, in session: AccountSession) -> String {
        if let name = facts.name {
            return RoomListText.title(RoomTitle(name, locale: parts.locale), locale: parts.locale)
        }
        if let item = session.list.displayed.first(where: { $0.id == room }) {
            return RoomListText.title(item.title, locale: parts.locale)
        }
        return room.rawValue
    }

    /// Gives the header, the rail and the toolbar their actions: the header's menu is the Conversation menu's items
    /// ([D54], `headerMenuMatchesTheConversationMenu`), its title opens the details, its facepile the members and its
    /// call segment the call; the rail's tabs choose the list's view and its tiles open their menus; the toolbar's search
    /// field searches.
    func configureShell() {
        for button in [header.star, header.bell, header.find] {
            button.target = router
        }
        header.headerMenu = { [weak self] in
            self?.headerMenu()
        }
        header.callMenu = { [weak self] in
            self?.callMenu()
        }
        header.onDetails = { [weak self] in
            self?.showDetails()
        }
        header.onMembers = { [weak self] in
            self?.showMembers()
        }
        header.onCall = { [weak self] in
            self?.pressCall()
        }
        toolbar.onSearch = { [weak self] text, scope in
            self?.runSearch(text, scope: scope)
        }
        let rail = shell.rail
        rail.onTab = { [weak self] tab in
            self?.chooseRailTab(tab)
        }
        rail.accountMenu = { [weak self] in
            self?.accountMenu()
        }
        rail.createMenu = { [weak self] in
            self?.createMenu()
        }
        rail.profileMenu = { [weak self] in
            self?.profileMenu()
        }
    }

    /// The header's ⋯ menu (3.7.2, 3.29.3): Conversation Details… ⌥⌘I | Add to Favourites, Mark as Read, Move to Low
    /// Priority, Tags › | Copy Link to Conversation, Find in Conversation ⌥⌘F, Jump to Date… | Verify… | Leave
    /// Conversation…, Forget Conversation… or Remove from List…, in `destructive`. Each item borrowed from the
    /// Conversation menu is shown exactly when that menu shows it, with its title, key, symbol and action, so its gate is
    /// the menu's; it adds only View › Show Details (titled Conversation Details… since it only opens) and Edit › Find ›
    /// Find in Conversation. Symbols show, as in the message menu.
    package func headerMenu() -> NSMenu? {
        guard let conversation = menuBar.menu(.conversation) else {
            return nil
        }
        menuBar.menuNeedsUpdate(conversation)
        let source = conversation.items
        let router = router
        func borrowed(_ action: FabricMenuAction) -> NSMenuItem? {
            guard let item = source.first(where: { $0.action == action.selector }) else {
                return nil
            }
            let copy = NSMenuItem(title: item.title, action: item.action, keyEquivalent: item.keyEquivalent)
            copy.keyEquivalentModifierMask = item.keyEquivalentModifierMask
            copy.isHidden = item.isHidden
            copy.image = item.image
            copy.tag = item.tag
            copy.target = router
            return copy
        }
        func own(_ title: String, _ action: FabricMenuAction, _ key: String, _ symbol: SymbolName) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action.selector, keyEquivalent: key)
            item.keyEquivalentModifierMask = [.command, .option]
            item.image = FabricSymbol.image(SymbolUse(symbol, 13.5))
            item.target = router
            return item
        }
        var tags: NSMenuItem?
        if let holder = source.first(where: { $0.identifier == FabricMenuBar.tagsIdentifier }) {
            let copy = NSMenuItem(title: holder.title, action: nil, keyEquivalent: "")
            copy.submenu = holder.submenu?.copy() as? NSMenu
            copy.isHidden = holder.isHidden
            copy.image = holder.image
            tags = copy
        }
        let leaving = [FabricMenuAction.leaveConversation, .forgetConversation, .removeFromList].compactMap(borrowed)
        leaving.forEach { $0.drawsAsDestructive() }
        let groups: [[NSMenuItem]] = [
            [own(L10n.headerConversationDetails(), .toggleDetails, "i", .infoCircle)],
            [borrowed(.togglePin), borrowed(.toggleRead), borrowed(.toggleLowPriority), tags].compactMap(\.self),
            [borrowed(.copyConversationLink), own(L10n.menuFindInConversation(), .findInConversation, "f", .magnifyingglass), borrowed(.jumpToDate)]
                .compactMap(\.self),
            [borrowed(.verifyPerson)].compactMap(\.self),
            leaving,
        ]
        let menu = NSMenu()
        for group in groups where group.contains(where: { !$0.isHidden }) {
            if !menu.items.isEmpty {
                menu.addItem(.separator())
            }
            group.forEach(menu.addItem)
        }
        if #available(macOS 27.0, *) {
            menu.items.forEach { $0.preferredImageVisibility = .visible }
        }
        return menu
    }

    /// The header call chevron's menu (3.25.1): Video Call, Voice Call, a separator and Share My Screen…, sending the
    /// Conversation menu's call actions, so each item is enabled exactly when its menu-bar item is.
    package func callMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: L10n.headerVideoCall(), action: FabricMenuAction.startVideoCall.selector, keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: L10n.headerVoiceCall(), action: FabricMenuAction.startVoiceCall.selector, keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: L10n.menuShareMyScreen(), action: FabricMenuAction.shareMyScreen.selector, keyEquivalent: ""))
        return menu
    }

    /// The rail's create menu (3.3.4): the File menu's New Message, New Group or Room…, Create Space… and Browse Public
    /// Rooms…, with their keys and actions, so each is enabled and gated as its File item is.
    package func createMenu() -> NSMenu {
        let menu = NSMenu()
        let symbols: [FabricMenuAction: SymbolName] = [
            .newMessage: .squareAndPencil, .newGroupOrRoom: .person2, .createSpace: .squareGrid2x2, .browsePublicRooms: .globe,
        ]
        let file = menuBar.menu(.file)?.items ?? []
        for action in [FabricMenuAction.newMessage, .newGroupOrRoom, .createSpace, .browsePublicRooms] {
            guard let source = file.first(where: { $0.action == action.selector }) else {
                continue
            }
            let item = NSMenuItem(title: source.title, action: action.selector, keyEquivalent: source.keyEquivalent)
            item.keyEquivalentModifierMask = source.keyEquivalentModifierMask
            item.isHidden = source.isHidden
            item.image = symbols[action].map { FabricSymbol.image(SymbolUse($0, 13.5)) } ?? nil
            menu.addItem(item)
        }
        return menu
    }

    /// The account tile's menu (3.19): one item per signed-in account in Settings > Accounts' order, its display name
    /// or user ID as title and the user ID as subtitle (" · Guest" after it for a guest), a checkmark on the window's
    /// account; choosing another switches the window. Then a separator, Add Account… and Settings….
    package func accountMenu() -> NSMenu {
        let menu = NSMenu()
        let shown = session?.surface.key
        for row in signedInAccounts {
            let user = row.userId.rawValue
            let item = NSMenuItem(title: user, action: #selector(MainWindowController.switchAccount(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = row.key.rawValue
            item.subtitle = row.access == .guest ? L10n.accountMenuGuestSubtitle(user: user) : user
            item.state = row.key == shown ? .on : .off
            item.image = menuAvatar(of: user)
            menu.addItem(item)
        }
        if !signedInAccounts.isEmpty {
            menu.addItem(.separator())
        }
        let add = NSMenuItem(title: L10n.accountMenuAddAccount(), action: #selector(MainWindowController.openAccountsSettings(_:)), keyEquivalent: "")
        add.target = self
        menu.addItem(add)
        let settings = NSMenuItem(title: L10n.menuSettings(), action: #selector(MainWindowController.openAccountsSettings(_:)), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        return menu
    }

    /// A menu item's 28 pt monogram of the person `user` (3.19, C28).
    private func menuAvatar(of user: String) -> NSImage {
        MonogramRenderer.image(
            MonogramInitials.person(name: nil, userID: user, side: 28, locale: parts.locale), hue: MonogramPalette.hue(for: user), side: 28)
    }

    /// An account menu item was chosen: the window shows that account (no history entry, 3.19).
    @objc func switchAccount(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let row = signedInAccounts.first(where: { $0.key.rawValue == raw }) else {
            return
        }
        guard row.key != session?.surface.key else {
            return
        }
        let opener = openAccount
        tasks.spawn { [weak self] in
            guard let opened = await opener(row.key) else {
                Log.ui.notice("the account chosen in the account menu could not be opened")
                return
            }
            self?.split.showRightCard(false)
            self?.show(session: opened)
        }
    }

    /// Add Account…, Settings… and Status…: Settings > Accounts.
    @objc func openAccountsSettings(_ sender: Any?) {
        openSettings(.accounts)
    }

    /// The own avatar's profile menu (3.3.4): a disabled header with the display name or user ID, the user ID as
    /// subtitle and the presence line; Status…, Show When I'm Online (a checkmark item sending what the Settings checkbox
    /// sends), View Profile, Settings… ⌘,, a separator, and Sign Out… (Remove Guest Account… for a guest), which opens
    /// Settings > Accounts, where 3.24's departure flow starts.
    package func profileMenu() -> NSMenu {
        let menu = NSMenu()
        guard let session else {
            menu.addItem(NSMenuItem(title: L10n.menuSettings(), action: FabricMenuAction.openSettings.selector, keyEquivalent: ","))
            return menu
        }
        let user = session.surface.account.userId.rawValue
        let presence = session.settings.presence
        let online = presence.showOnline != .hidden
        let head = NSMenuItem(title: user, action: nil, keyEquivalent: "")
        head.subtitle = online ? L10n.profileMenuOnline() : L10n.profileMenuOffline()
        head.isEnabled = false
        head.image = menuAvatar(of: user)
        menu.addItem(head)
        menu.addItem(.separator())
        let status = NSMenuItem(title: L10n.profileMenuStatus(), action: #selector(MainWindowController.openAccountsSettings(_:)), keyEquivalent: "")
        status.target = self
        menu.addItem(status)
        let show = NSMenuItem(title: L10n.profileMenuShowOnline(), action: #selector(MainWindowController.toggleShowOnline(_:)), keyEquivalent: "")
        show.target = self
        show.state = online ? .on : .off
        menu.addItem(show)
        let profile = NSMenuItem(title: L10n.profileMenuViewProfile(), action: #selector(MainWindowController.viewOwnProfile(_:)), keyEquivalent: "")
        profile.target = self
        menu.addItem(profile)
        menu.addItem(NSMenuItem(title: L10n.menuSettings(), action: FabricMenuAction.openSettings.selector, keyEquivalent: ","))
        menu.addItem(.separator())
        let guest = session.capabilities.current.tokenAccess == .guest
        let leave = NSMenuItem(
            title: guest ? L10n.profileMenuRemoveGuest() : L10n.profileMenuSignOut(), action: #selector(MainWindowController.openAccountsSettings(_:)),
            keyEquivalent: "")
        leave.target = self
        menu.addItem(leave)
        return menu
    }

    /// Show When I'm Online: the presence the Settings checkbox sets, flipped.
    @objc func toggleShowOnline(_ sender: Any?) {
        guard let presence = session?.settings.presence else {
            return
        }
        let show = presence.showOnline == .hidden
        tasks.spawn {
            if case .notRecorded(let failure) = await presence.setShowOnline(show) {
                Log.ui.error("the presence choice could not be recorded: \(String(describing: failure), privacy: .public)")
            }
        }
    }

    /// View Profile: the user's own profile in the right card.
    @objc func viewOwnProfile(_ sender: Any?) {
        guard let session else {
            return
        }
        showProfile(session.surface.account.userId, of: session.surface.key)
    }

    /// Shows `session`'s account on the rail, its spaces in the rail's space region, and the tabs and the locked state
    /// the session reads.
    func showRail(of session: AccountSession) {
        let user = session.surface.account.userId
        shell.rail.show(account: RailAccount(user: user.rawValue, server: user.server.rawValue, displayName: nil, locale: parts.locale))
        let spaces = session.rail
        shell.rail.showSpaces(spaces.view)
        shell.rail.hasSpaces = !spaces.displayed.isEmpty
        spaces.spacesChanged = { [weak self] any in
            self?.shell.rail.hasSpaces = any
        }
        session.filterChanged = { [weak self, weak session] in
            guard let self, let session, self.session === session else {
                return
            }
            self.followListScope()
        }
        session.health.presentationChanged = { [weak self, weak session] presentation in
            guard let self, let session, self.session === session else {
                return
            }
            self.followLock(presentation)
        }
        followLock(session.health.presentation)
        followListScope()
        toolbar.searchPlaceholder(server: user.server.rawValue)
    }

    /// The rail's tabs mark the list's view: Home for every conversation, DMs for the direct messages, and none while a
    /// space is the list's scope (3.5.1); the space tiles ring the chosen space.
    func followListScope() {
        guard let session else {
            shell.rail.choose(.home)
            return
        }
        switch session.listModel.filter {
        case .all: shell.rail.choose(.home)
        case .people: shell.rail.choose(.directMessages)
        case .unread, .section, .space: shell.rail.choose(nil)
        }
    }

    /// The window's account is locked or active again ([S20], CR-W14-25): the locked stand-ins, and the shell's actions
    /// the lock disables (the search field, Back and Forward, the rail's tabs, space tiles and +).
    func followLock(_ presentation: SessionPresentation) {
        let locked: LockedAccountState = presentation == .restricted(.locked) ? .locked : .active
        lockedSlots.apply(locked)
        let isLocked = locked == .locked
        toolbar.isLocked = isLocked
        shell.rail.isLocked = isLocked
        session?.rail.isEnabled = !isLocked
    }

    /// A rail tab was clicked: it chooses the list's view as its View menu item does; a view no responder answers yet
    /// (Mentions, until W14.4's view) beeps and leaves the tabs as they are.
    private func chooseRailTab(_ tab: RailTab) {
        let action: FabricMenuAction =
            switch tab {
            case .home: .showMessagesScope
            case .directMessages: .showPeople
            case .mentions: .showMentions
            }
        guard router.perform(action, sender: nil) == .delivered else {
            statistics.beeps += 1
            if case .onScreen = parts.presentation {
                NSSound.beep()
            }
            return
        }
        followListScope()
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

    /// The header's call segment (3.25.1): places a voice call while the button is ready, or answers or shows the call
    /// while it reads Join or the call is under way.
    func pressCall() {
        switch menuRules.callItem {
        case .menu(.enabled): perform(.startVoiceCall)
        case .join: pressJoin()
        case .menu(.disabled), .hidden: return
        }
    }

    /// The header's Join and in-call segment: answers the call ringing for the user, or brings the call window forward.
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

    /// The header's title: the conversation's details, the person's profile for a one-to-one conversation and the room's
    /// details otherwise; it opens them and never closes the right card (3.7.1 item 4).
    func showDetails() {
        guard let session, session.shownRoom != nil else {
            return
        }
        if case .person(let avatar) = header.content?.kind, case .personMonogram(let id, _) = avatar, let user = try? UserId(id) {
            showProfile(user, of: session.surface.key)
            return
        }
        showRoomInfo()
    }

    /// Conversation › Add to Favourites or Remove from Favourites on the shown conversation, as the list row's item does
    /// (3.4.5): a new favourite goes after every stored favourite, whatever the list's view, scope or page shows; when no
    /// order fits after them, the favourites are given fresh orders spread over the range in their order, the new one
    /// last.
    func togglePin() {
        guard let session, let room = session.shownRoom, case .joined(let facts) = conversation else {
            return
        }
        let actions = session.actions
        let pinned = facts.tags.contains(.favourite)
        let readers = session.surface.readers
        let recorded = { [weak self] in self?.statistics.pinsRecorded += 1 }
        tasks.spawn { [weak self] in
            do {
                if pinned {
                    try await actions.unpin(room)
                    recorded()
                    return
                }
                let ordered = try await readers.read { snapshot throws(StoreFailure) in
                    let favourites = try ConversationMenuReads.rooms(taggedWith: .favourite, in: snapshot).filter { $0 != room }
                    return try ConversationMenuReads.ordered(under: .favourite, of: favourites, in: snapshot)
                }.value
                switch PinOrder.appending(after: ordered.compactMap(\.order)) {
                case .order(let order):
                    try await actions.pin(room, order: order)
                case .renumber:
                    for (index, favourite) in (ordered.map(\.room) + [room]).enumerated() {
                        let spread = Double(index + 1) / Double(ordered.count + 2)
                        try await actions.pin(favourite, order: try TagOrder(try JSONNumber("\(spread)")))
                    }
                }
                recorded()
            } catch {
                Log.ui.error("a pin could not be recorded: \(String(describing: error), privacy: .public)")
                self?.parts.prompts.inform(RoomAdminCopy.failure(.storage), on: self?.window)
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

/// Follows one conversation's facts while it is shown: reads them once and again at every commit of the account's feed,
/// handing each reading that differs from the last to `changed`.
@MainActor
final class ConversationWatch {
    /// The reads, counted in the account feed's census, so a scene at rest has read the shown conversation's facts (the
    /// listener parks at the feed's tracked wait between commits).
    private let tasks: ModelTasks

    /// Follows `room` of `session`.
    init(session: AccountSession, room: RoomId, changed: @escaping @MainActor (ShownConversationFacts) -> Void) {
        tasks = ModelTasks(census: session.surface.feed.census)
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
                let name: RoomDisplayName?
                let directness: Directness?
                switch try RoomSummaryRead.summary(of: room, in: snapshot) {
                case .summarised(let summary):
                    name = summary.displayName
                    directness = summary.directness
                case .notSummarised:
                    name = nil
                    directness = nil
                }
                func facts(_ menu: MenuConversation) -> ShownConversationFacts {
                    ShownConversationFacts(room: room, menu: menu, header: header, name: name, directness: directness)
                }
                let membership = try RoomFacts(account: user).ownMembership(of: room, in: snapshot)
                switch membership {
                case .known(.invited): return facts(.invited)
                case .known(.left), .known(.banned): return facts(.held)
                case .known(.joined): break
                default: return facts(.none)
                }
                let tags = try ConversationMenuReads.tags(of: room, in: snapshot)
                let placing = try ConversationMenuReads.callPlacing(by: user, in: room, in: snapshot)
                let setting: AlertsSetting = try NotificationRulesReading.roomSetting(of: room, account: user, in: snapshot) == .mute ? .muted : .alerting
                return facts(.joined(JoinedConversationFacts(tags: tags, placing: placing, alerts: .read(setting))))
            }.value
        } catch {
            Log.ui.error("the shown conversation's facts could not be read: \(String(describing: error), privacy: .public)")
            return ShownConversationFacts(room: room, menu: .none, header: nil, name: nil, directness: nil)
        }
    }
}

/// What the shell reads of the shown conversation: the menu's facts, the header's, and the summary's name and
/// directness.
nonisolated package struct ShownConversationFacts: Sendable, Equatable {
    /// The conversation read.
    package let room: RoomId
    /// The Conversation menu's facts.
    package let menu: MenuConversation
    /// The header's facts, unless the store could not be read.
    package let header: StoredHeaderFacts?
    /// The summary's display name, once summarised.
    package let name: RoomDisplayName?
    /// Whether the summary lists it as a direct chat.
    package let directness: Directness?

    /// Facts as read.
    package init(room: RoomId, menu: MenuConversation, header: StoredHeaderFacts?, name: RoomDisplayName?, directness: Directness?) {
        self.room = room
        self.menu = menu
        self.header = header
        self.name = name
        self.directness = directness
    }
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

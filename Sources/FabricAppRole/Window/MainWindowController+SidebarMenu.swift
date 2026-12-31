internal import AppKit
internal import FabricAccount
internal import FabricComponents
internal import FabricCore
internal import FabricJSON
internal import FabricNotify
internal import FabricPresentation
internal import FabricProtocol
internal import FabricRichText
internal import FabricStore
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import FabricWork
internal import os

/// The sidebar's context menus (DESIGN.md 3.4.5): a room or direct message row's, in Slack's channel-menu order mapped to
/// Fabric's items, and a section header's create items and Mark All as Read; with the Tags › submenu, which the row's menu, Conversation ›
/// Tags and the header's ⋯ copy all fill from `tagsMenu(of:in:)`, the one list of the account's user tags. Every item acts
/// on the row's own room, whatever the window shows; an item whose fact does not hold is left out, never disabled, and a
/// separator with nothing after it goes too.
extension MainWindowController {
    /// The context menu of the sidebar row `row`: a room's, a section header's or an Add row's; nil for a row that has
    /// none (a link, the rule under the links, an empty section's hint).
    func sidebarMenu(for row: SidebarRow, in source: RoomListViewController? = nil) -> NSMenu? {
        guard let session, lockedSlots.state == .active else {
            return nil
        }
        switch row {
        case .room(let item, let section):
            let menu = roomMenu(of: item, in: section, session: session)
            let list = source ?? session.list
            if item.standing == .member, section != .invitations, list.draftRooms.contains(item.id), let resume = list.resumeDraft {
                let room = item.id
                menu?.insertItem(DetailsMenuItem(title: L10n.newMessageResumeDraft()) { resume(room) }, at: 0)
            }
            return menu
        case .header(let header): return sectionMenu(of: header.section, list: source ?? session.list, session: session)
        case .add(let section): return addMenu(of: section)
        case .link, .divider: return nil
        }
    }

    // MARK: A room's menu

    /// Builds the same menu a contextual click on the keyboard's row would use.
    func sidebarShortcutMenu() -> NSMenu? {
        guard let row = session?.list.rowUnderShortcutCursor else { return nil }
        return sidebarMenu(for: row)
    }

    /// Identifies a contextual item and displays its current assignment.
    private func identify(_ item: NSMenuItem, as action: NavigationShortcuts.SidebarAction) -> NSMenuItem {
        item.identifier = NSUserInterfaceItemIdentifier(action.command.id)
        Self.applyShortcut(action.command, to: item)
        return item
    }

    /// The live menu item behind a sidebar command, including an item in its Tags submenu.
    func sidebarShortcutItem(_ action: NavigationShortcuts.SidebarAction) -> NSMenuItem? {
        guard let menu = sidebarShortcutMenu() else { return nil }
        let items = menu.items.flatMap { [$0] + ($0.submenu?.items ?? []) }
        return items.first { $0.identifier?.rawValue == action.command.id && !$0.isHidden && $0.isEnabled }
    }

    /// Runs the existing contextual action through its normal target.
    func performSidebarShortcut(_ action: NavigationShortcuts.SidebarAction) {
        guard let item = sidebarShortcutItem(action) else { return }
        if let submenu = item.submenu {
            session?.list.openShortcutMenu(submenu)
        } else if let selector = item.action {
            NSApp.sendAction(selector, to: item.target, from: item)
        }
    }

    /// An invitation row's menu (hostile-input B17), which is also the row's VoiceOver actions: Decline; Block…, which
    /// asks, then ignores whoever sent the invitation and declines it, where the invitation names its inviter and the
    /// account may ignore people; and, while the section lists more than one invitation, Decline All Invitations…, which
    /// reads every listed invitation from the store and asks with their count. Every item asks first or acts only on
    /// its own choice, never on a hover. A knocked row has its own menu.
    private func invitationMenu(of item: RoomListItem, session: AccountSession) -> NSMenu? {
        let room = item.id
        let menu = NSMenu()
        if let decision = session.invitationDecisionContent(in: room) {
            if decision.buttons.contains(.declineWithoutBlocking) {
                menu.addItem(DetailsMenuItem(title: InvitationBlockDecision.declineWithoutBlockingTitle) { [weak session] in
                    session?.declineWithoutBlocking(in: room)
                })
            }
            if decision.buttons.contains(.retryBlock) {
                menu.addItem(DetailsMenuItem(title: InvitationBlockDecision.retryBlockTitle) { [weak session] in
                    session?.retryInvitationBlock(in: room)
                })
            }
            if decision.buttons.contains(.retryDecline) {
                menu.addItem(DetailsMenuItem(title: InvitationBlockDecision.retryDeclineTitle) { [weak session] in
                    session?.retryInvitationDecline(in: room)
                })
            }
            return menu.items.isEmpty ? nil : menu
        }
        if session.canDeclineInvitation(in: room) {
            menu.addItem(identify(DetailsMenuItem(title: AppCopy.declineInvite) { [weak session, weak self] in
                session?.declineInvite(room) { message in self?.session?.ui.inform(message, on: self?.window) }
            }, as: .decline))
            if case .invitation = item.preview, AccountSession.canBlockInvitation(session.capabilities.current) {
                menu.addItem(identify(
                    DetailsMenuItem(title: L10n.invitationBlock()) { [weak session] in session?.blockInviter(of: room) }, as: .block))
            }
        }
        if session.canDeclineBulkInvitations, session.list.displayed.filter({ $0.section == .invites && $0.standing != .knocked }).count > 1 {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            menu.addItem(identify(
                DetailsMenuItem(title: L10n.cardDeclineAllInvitations()) { [weak session] in session?.declineAllInvitations() }, as: .declineAll))
        }
        return menu.items.isEmpty ? nil : menu
    }

    /// A room row's menu: joined, held (left, removed or banned) or knocked, each as 3.4.5 lists it.
    private func roomMenu(of item: RoomListItem, in section: SidebarSectionID, session: AccountSession) -> NSMenu? {
        let room = item.id
        let account = session.capabilities.current
        var groups: [[NSMenuItem]] = []
        switch item.standing {
        case .member:
            guard section != .invitations else {
                return invitationMenu(of: item, session: session)
            }
            // Slack's channel or conversation menu: details, Copy ›, Star, then Fabric's own list items; Slack's
            // notification section on a room, its More options › holding low priority; Leave last.
            let direct = item.face != .room
            let tags = account.availability(of: .tagRoom) == .offered
            let name = RoomListText.title(item.title, locale: parts.locale)
            var first: [NSMenuItem] = [detailsItem(room, direct: direct, session: session), copyMenuItem(room, named: name, session: session)]
            if tags {
                let favourite = item.favourite
                let title =
                    switch (direct, favourite) {
                    case (false, false): L10n.sidebarMenuStarRoom()
                    case (false, true): L10n.sidebarMenuUnstarRoom()
                    case (true, false): L10n.sidebarMenuStarConversation()
                    case (true, true): L10n.sidebarMenuUnstarConversation()
                    }
                first.append(identify(DetailsMenuItem(title: title) { [weak self] in self?.setFavourite(room, to: !favourite, in: session) }, as: .favourite))
            }
            let commands = sidebarCommands(of: item, session: session)
            var notify = direct ? nil : notifyGroup(of: room, session: session)
            let more = notify.map { _ in moreOptionsItem() }
            for command in commands where !command.kind.destructive {
                let menuItem = DetailsMenuItem(title: command.kind.menuTitle) { command.perform() }
                switch command.kind {
                // On a room, Hide Alerts stands in its notification section until the room's levels replace it.
                case .hideAlerts, .showAlerts:
                    if notify == nil { first.append(identify(menuItem, as: .alerts)) } else { notify?.append(identify(menuItem, as: .alerts)) }
                default: first.append(menuItem)
                }
            }
            if tags {
                let low = item.lowPriority
                let lowItem = DetailsMenuItem(title: low ? L10n.cardRemoveFromLowPriority() : L10n.cardMoveToLowPriority()) { [weak self] in
                    self?.setLowPriority(room, to: !low, in: session)
                }
                let tagsItem = NSMenuItem(title: L10n.menuTags(), action: nil, keyEquivalent: "")
                tagsItem.submenu = tagsMenu(of: room, in: session, item: item, newTag: L10n.cardNewTag())
                if let more { more.submenu?.addItem(identify(lowItem, as: .lowPriority)) } else { first.append(identify(lowItem, as: .lowPriority)) }
                first.append(identify(tagsItem, as: .tagMenu))
            }
            groups.append(first)
            if let notify, let more {
                groups.append(notify + [more])
            }
            if let command = commands.first(where: { $0.kind == .leave }) {
                let leave = DetailsMenuItem(title: direct ? L10n.sidebarMenuLeaveConversation() : L10n.sidebarMenuLeaveRoom()) { command.perform() }
                leave.drawsAsDestructive()
                groups.append([identify(leave, as: .leave)])
            }
            let menu = Self.menu(of: groups)
            if let menu, let heading = notify?.first, let more {
                fillNotify(menu, between: heading, and: more, room: room, session: session)
            }
            return menu
        case .held:
            // A held row is a removal or a ban (DC 10.5). Forget where the account may forget and the server did not
            // forget with the removal; otherwise Remove from List…, or the row would stay for good (3.4.5, 3.4.6).
            let name = RoomListText.title(item.title, locale: parts.locale)
            let last: NSMenuItem
            if account.availability(of: .forget) == .offered, !account.policy.forgetsOnLeave {
                last = DetailsMenuItem(title: L10n.cardForgetConversation()) { [weak self, weak session] in
                    guard let self, let session else {
                        return
                    }
                    self.confirmForget(room, named: name, in: session)
                }
            } else {
                last = DetailsMenuItem(title: L10n.cardRemoveFromList()) { [weak self, weak session] in
                    guard let self, let session else {
                        return
                    }
                    self.confirmRemoveFromList(room, named: name, in: session)
                }
            }
            last.drawsAsDestructive()
            let command: NavigationShortcuts.SidebarAction = account.availability(of: .forget) == .offered && !account.policy.forgetsOnLeave ? .forget : .remove
            groups = [[copyLinkItem(room, session: session)], [identify(last, as: command)]]
        case .knocked:
            let cancel = DetailsMenuItem(title: L10n.cardCancelRequest()) { [weak self, weak session] in
                guard let session else {
                    return
                }
                self?.cancelRequest(room, in: session)
            }
            groups = [[identify(cancel, as: .cancelRequest)], [copyLinkItem(room, session: session)]]
        }
        return Self.menu(of: groups)
    }

    private func copyLinkItem(_ room: RoomId, session: AccountSession) -> NSMenuItem {
        identify(DetailsMenuItem(title: L10n.sidebarMenuCopyLink()) { [weak self, weak session] in
            guard let session else {
                return
            }
            self?.copyLink(of: room, in: session)
        }, as: .copyLink)
    }

    /// Slack's details › for `room`, Conversation details › on a direct conversation: View details, then Search in it.
    private func detailsItem(_ room: RoomId, direct: Bool, session: AccountSession) -> NSMenuItem {
        let view = viewDetailsItem(room, session: session)
        view.title = direct ? L10n.sidebarMenuViewConversationDetails() : L10n.sidebarMenuViewRoomDetails()
        let search = DetailsMenuItem(title: direct ? L10n.sidebarMenuSearchInConversation() : L10n.sidebarMenuSearchInRoom()) {
            [weak self, weak session] in
            guard let self, let session else {
                return
            }
            self.search(in: room, of: session)
        }
        let holder = NSMenuItem(title: direct ? L10n.sidebarMenuConversationDetails() : L10n.sidebarMenuRoomDetails(), action: nil, keyEquivalent: "")
        holder.submenu = NSMenu()
        holder.submenu?.minimumWidth = MenuCard.width
        holder.submenu?.items = [view, search]
        return holder
    }

    /// Slack's Copy › for `room`, shown as `name`: Copy name, then Copy link, on Slack's narrow submenu.
    private func copyMenuItem(_ room: RoomId, named name: String, session: AccountSession) -> NSMenuItem {
        let copyName = DetailsMenuItem(title: L10n.sidebarMenuCopyName()) { [weak self] in
            self?.pane.pasteboard.clearContents()
            self?.pane.pasteboard.setString(name, forType: .string)
        }
        let holder = NSMenuItem(title: L10n.headerCopyMenu(), action: nil, keyEquivalent: "")
        holder.submenu = NSMenu()
        holder.submenu?.minimumWidth = MenuCard.leastWidth
        holder.submenu?.items = [copyName, copyLinkItem(room, session: session)]
        return holder
    }

    /// Slack's "Notify you about…" section for `room`, its heading first; Hide Alerts under it until the room's levels
    /// replace it once its notification state is read (`fillNotify`). Nil where the account may not set a room's level.
    private func notifyGroup(of room: RoomId, session: AccountSession) -> [NSMenuItem]? {
        guard session.capabilities.current.availability(of: .setRoomNotificationLevel) == .offered else {
            return nil
        }
        return [MenuCard.headingItem(L10n.headerNotifyHeading())]
    }

    /// Slack's More options › of a room's notification section, low priority later standing in for Advanced settings.
    private func moreOptionsItem() -> NSMenuItem {
        let preferences = NSMenuItem(title: L10n.sidebarMenuEditDefaultPreferences(), action: #selector(editDefaultNotificationPreferences(_:)), keyEquivalent: "")
        preferences.target = self
        let more = NSMenuItem(title: L10n.headerNotifyMoreOptions(), action: nil, keyEquivalent: "")
        more.submenu = NSMenu()
        more.submenu?.minimumWidth = MenuCard.width
        more.submenu?.addItem(preferences)
        return more
    }

    /// Puts `room`'s levels between `heading` and `more` as Slack's one-line rows: at once from the state read ahead, then
    /// again from the store where it changed since.
    private func fillNotify(_ menu: NSMenu, between heading: NSMenuItem, and more: NSMenuItem, room: RoomId, session: AccountSession) {
        let early = session.rowNotifyStates[room]
        if let early {
            placeNotify(early, in: menu, between: heading, and: more)
        }
        let readers = session.surface.readers
        let user = session.surface.account.userId
        tasks.spawn { [weak self, weak menu, weak heading, weak more, weak session] in
            let read = try? await readers.read { snapshot throws(StoreFailure) in try NotificationRulesReading.room(room, of: user, in: snapshot) }.value
            guard let state = read else {
                return
            }
            session?.rowNotifyStates[room] = state
            guard state != early, let self, let menu, let heading, let more else {
                return
            }
            self.placeNotify(state, in: menu, between: heading, and: more)
        }
    }

    /// Replaces the rows between `heading` and `more` with the levels of `state`.
    private func placeNotify(_ state: RoomNotificationState, in menu: NSMenu, between heading: NSMenuItem, and more: NSMenuItem) {
        let start = menu.index(of: heading)
        guard start >= 0 else {
            return
        }
        let room = state.room
        let (level, levels) = DetailsPlan.notifications(state)
        let items = notifyLevelItems(levels, current: level, saving: nil, action: #selector(rowNotificationLevelChosen(_:)))
        for item in items where levels.levels.indices.contains(item.tag) {
            item.representedObject = RowLevelChoice(room: room, level: levels.levels[item.tag], current: level)
            item.subtitle = nil
        }
        while menu.items.indices.contains(start + 1), menu.items[start + 1] !== more, !menu.items[start + 1].isSeparatorItem {
            menu.removeItem(at: start + 1)
        }
        for (offset, item) in items.enumerated() {
            menu.insertItem(item, at: start + 1 + offset)
        }
    }

    /// A level chosen from a row's notification section: the row's room takes it; the current level writes nothing.
    @objc func rowNotificationLevelChosen(_ sender: NSMenuItem) {
        guard let session, let choice = sender.representedObject as? RowLevelChoice, choice.level != choice.current else {
            return
        }
        let alerts = session.alerts
        let ui = session.ui
        let setting = DetailsPlan.setting(for: choice.level)
        tasks.spawn { [weak self, weak session] in
            if case .failed(let failure) = await alerts.apply(.rule(.room(choice.room, setting))) {
                PressRecording.refused(.notificationLevel, failure, inform: { ui.inform($0, on: self?.window) })
            } else if let known = session?.rowNotifyStates[choice.room] {
                session?.rowNotifyStates[choice.room] = RoomNotificationState(room: choice.room, setting: setting, defaultLevel: known.defaultLevel)
            }
        }
    }

    /// More options › Edit default preferences: Settings › Notifications.
    @objc func editDefaultNotificationPreferences(_ sender: NSMenuItem) {
        openSettings(.notifications)
    }

    /// View Details for `room`: the conversation shown with its details open, as Slack's View channel details.
    private func viewDetailsItem(_ room: RoomId, session: AccountSession) -> NSMenuItem {
        identify(DetailsMenuItem(title: L10n.sidebarViewDetails()) { [weak self, weak session] in
            guard let self, let session else {
                return
            }
            session.open(room, origin: .pointer, choosing: true)
            self.openDetails(of: room, in: session, shownOnly: false)
        }, as: .details)
    }

    // MARK: A section's menu

    /// A section header's menu, which its More actions button and a secondary click open, as Slack's section menu: the
    /// section's name as its heading, then for the rooms Create a room and Browse rooms, for direct messages Start direct
    /// message, for Starred Create a room, each with Slack's glyph and the File menu's own action and gating but no keys;
    /// then Mark all as read while one of the section's rooms is unread.
    private func sectionMenu(of section: SidebarSectionID, list: RoomListViewController, session: AccountSession) -> NSMenu? {
        let creating: [FabricMenuAction] =
            switch section {
            case .rooms: [.newGroupOrRoom, .browsePublicRooms]
            case .directMessages: [.newMessage]
            case .favourites: [.newGroupOrRoom]
            case .invitations, .userTag, .subspace, .lowPriority: []
            }
        // The File menu's items in Slack's words, each with Slack's glyph.
        let words: [FabricMenuAction: String] = [
            .newGroupOrRoom: L10n.cardCreateRoom(), .browsePublicRooms: L10n.cardBrowseRooms(), .newMessage: L10n.cardNewMessage(),
        ]
        let glyphs: [FabricMenuAction: NSImage] = [
            .newGroupOrRoom: MenuCard.centredGlyphImage(SlackGlyph.hash.image(label: "")),
            .browsePublicRooms: IconOutline.rooms.image(side: AppKitMenuCardSurface.symbolSide),
            .newMessage: MenuCard.centredGlyphImage(SlackGlyph.directMessagesSection.image(label: "")),
        ]
        let items = creating.compactMap { action -> NSMenuItem? in
            let item = fileMenuItem(action)
            item?.title = words[action] ?? item?.title ?? ""
            // No keys shown, as Slack's section menu shows none.
            item?.keyEquivalent = ""
            if let glyph = glyphs[action] {
                item?.image = glyph
            }
            return item
        }.filter { !$0.isHidden }
        let groups = [items, markAllAsRead(in: section, list: list, session: session)].filter { !$0.isEmpty }
        guard let first = groups.first else {
            return nil
        }
        return Self.menu(of: [[MenuCard.headingItem(section.title)] + first] + groups.dropFirst())
    }

    /// The menu of a section's Add row, as Slack's Add channels opens it (the reference Slack, 2026-12-05): for the rooms
    /// Create a new group or room and Browse public rooms, each sending its File menu item's action (New Group or Room…,
    /// Browse Public Rooms…), so it is enabled and gated as that item is; with no keys shown, as Slack shows none there.
    private func addMenu(of section: SidebarSectionID) -> NSMenu? {
        let rows: [(action: FabricMenuAction, title: String)] =
            switch section {
            case .rooms: [(.newGroupOrRoom, L10n.sidebarAddRoomsCreate()), (.browsePublicRooms, L10n.sidebarAddRoomsBrowse())]
            case .invitations, .favourites, .userTag, .subspace, .directMessages, .lowPriority: []
            }
        let items = rows.compactMap { row -> NSMenuItem? in
            guard let source = fileMenuSource(row.action), !source.isHidden else {
                return nil
            }
            let item = NSMenuItem(title: row.title, action: row.action.selector, keyEquivalent: "")
            // This window's router, so the items answer for the window whose sidebar opened them.
            item.target = router
            return item
        }
        return Self.menu(of: [items])
    }

    /// Mark All as Read for `section` while one of its rooms is unread and the account may mark rooms read; else nothing.
    private func markAllAsRead(in section: SidebarSectionID, list: RoomListViewController, session: AccountSession) -> [NSMenuItem] {
        guard session.capabilities.current.availability(of: .markRead) == .offered else {
            return []
        }
        let unread = list.rows.compactMap { row -> RoomId? in
            guard case .room(let item, let rowSection) = row, rowSection == section, item.standing == .member, Self.isUnread(item.badge) else {
                return nil
            }
            return item.id
        }
        guard !unread.isEmpty else {
            return []
        }
        let markAll = DetailsMenuItem(title: L10n.cardMarkAllAsRead()) { [weak self, weak session] in
            guard let session else {
                return
            }
            for room in unread {
                self?.setRead(room, to: true, in: session)
            }
        }
        return [identify(markAll, as: .readSection)]
    }

    // MARK: Tags

    /// The tags `room` carries and the account's tag choices: the shown conversation's stored tags when `room` is it,
    /// else its list row's, so a room outside the sidebar's current space still shows its own checks (C-268).
    private func userTagFacts(of room: RoomId, in session: AccountSession, item: RoomListItem? = nil) -> (known: [UserTag], applied: Set<TagName>) {
        let applied: Set<TagName>
        if session === self.session, room == session.shownRoom, case .joined(let read) = conversation {
            applied = read.tags.names
        } else {
            let row = item ?? session.listModel.content.items.first { $0.id == room }
            applied = Set(row?.userTags.map(\.name) ?? [])
        }
        let carried = applied.compactMap { name -> UserTag? in
            if case .user(let tag) = name.meaning { return tag }
            return nil
        }
        return (session.listModel.accountTags + carried, applied)
    }

    /// The Tags › submenu of `room`: every user tag of the account, whatever space or page the sidebar shows, by name,
    /// each checked where the room has it and toggling it; then `newTag` (New Tag…), which asks for a name and tags the room.
    func tagsMenu(of room: RoomId, in session: AccountSession, item: RoomListItem? = nil, newTag: String = L10n.menuNewTag()) -> NSMenu {
        let menu = NSMenu(title: L10n.menuTags())
        let facts = userTagFacts(of: room, in: session, item: item)
        let own = facts.applied
        var keys: [String: [TagName]] = [:]
        for tag in facts.known where !(keys[tag.displayName] ?? []).contains(tag.name) {
            keys[tag.displayName, default: []].append(tag.name)
        }
        for (title, names) in keys.sorted(by: { $0.key.localizedStandardCompare($1.key) == .orderedAscending }) {
            let carried = names.filter(own.contains)
            let tagged = !carried.isEmpty
            let patches: [TagPatch] = tagged ? carried.map(TagPatch.remove) : [.add(Self.preferredKey(of: names), nil)]
            let item = DetailsMenuItem(title: title) { [weak self, weak session] in
                guard let session else {
                    return
                }
                self?.editTags(of: room, patches, in: session)
            }
            item.state = tagged ? .on : .off
            menu.addItem(item)
        }
        if !menu.items.isEmpty {
            menu.addItem(.separator())
        }
        menu.addItem(
            identify(DetailsMenuItem(title: newTag) { [weak self, weak session] in
                guard let session else {
                    return
                }
                self?.askNewTag(for: room, in: session)
            }, as: .newTag))
        return menu
    }

    /// Tags › of the shown conversation, as Conversation › Tags and the header's ⋯ copy show it; nil without one.
    func shownTagsMenu(newTag: String = L10n.menuNewTag()) -> NSMenu? {
        guard let session, let room = session.shownRoom, case .joined = conversation else {
            return nil
        }
        return tagsMenu(of: room, in: session, newTag: newTag)
    }

    /// Fills Conversation › Tags › `menu` with the shown conversation's tags as it opens.
    func fillShownTags(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let source = shownTagsMenu() else {
            return
        }
        for item in source.items {
            source.removeItem(item)
            menu.addItem(item)
        }
    }

    /// Opens the New Tag sheet over `room` (DESIGN 3.4.6, C-270); its Add closes it and tags `room` with the name: the
    /// account's own tag of that name where it has one (`preferredKey`), else `u.` and the name (`room_tagging.md`).
    private func askNewTag(for room: RoomId, in session: AccountSession) {
        let controller = FormHosting.newTag(add: { [weak self, weak session] name in
            guard let self, let session else {
                return
            }
            self.closeNewTag(of: room)
            let same = self.userTagFacts(of: room, in: session).known.filter { $0.displayName == name }.map(\.name)
            let key = same.isEmpty ? TagName.unknown("u.\(name)") : Self.preferredKey(of: same)
            self.editTags(of: room, [.add(key, nil)], in: session)
        }, cancel: { [weak self] in self?.closeNewTag(of: room) })
        present(.newTag(room: room), titled: L10n.sidebarNewTagTitle(), in: session.ui, controller: controller)
    }

    /// Closes `room`'s New Tag sheet, if it is the form shown.
    private func closeNewTag(of room: RoomId) {
        if case .newTag(let shown)? = form?.kind, shown == room {
            closeForm()
        }
    }

    // MARK: Acting on a room

    /// The key a Tags › item adds for one shown name: the `u.` key where the account has one, else the name it has, so
    /// pressing the item never adds a second key the room's section would merge with the first (C-267).
    private static func preferredKey(of names: [TagName]) -> TagName {
        names.first { $0.wireValue.hasPrefix("u.") } ?? names[0]
    }

    /// Applies one Tags › press to `room` as one edit: every key behind the shown name removed, or the preferred key added.
    func editTags(of room: RoomId, _ patches: [TagPatch], in session: AccountSession) {
        let actions = session.actions
        session.ui.spawn { [weak self] ui in
            do {
                try await actions.editTags(room, patches)
            } catch {
                Log.ui.error("a tag change could not be recorded: \(cases: error)")
                ui.inform(RoomAdminCopy.failure(.storage), on: self?.window)
            }
        }
    }

    /// Marks `room` read (its receipt and read marker at its newest event, every thread included) or unread.
    func setRead(_ room: RoomId, to read: Bool, from event: EventId? = nil, in session: AccountSession) {
        let actions = session.actions
        session.ui.spawn { [weak self] ui in
            await PressRecording.record(read ? .markRead : .markUnread, inform: { ui.inform($0, on: self?.window) }) { () throws(CommandSubmitFailure) in
                if read {
                    try await actions.markRead(room)
                } else {
                    try await actions.markUnread(room, from: event)
                }
            }
        }
    }

    /// Hides or shows `room`'s alerts through the per-room notification edit.
    func setAlertsHidden(_ room: RoomId, to hidden: Bool, in session: AccountSession) {
        let alerts = session.alerts
        let ui = session.ui
        tasks.spawn { [weak self] in
            if case .failed(let failure) = await alerts.apply(.rule(.room(room, hidden ? .mute : .defaultSetting))) {
                PressRecording.refused(.alerts, failure, inform: { ui.inform($0, on: self?.window) })
            }
        }
    }

    /// Moves `room` to Low Priority or out of it.
    func setLowPriority(_ room: RoomId, to low: Bool, in session: AccountSession) {
        let actions = session.actions
        let ui = session.ui
        tasks.spawn { [weak self] in
            await PressRecording.record(.lowPriority, inform: { ui.inform($0, on: self?.window) }) { () throws(CommandSubmitFailure) in
                if low {
                    try await actions.moveToLowPriority(room)
                } else {
                    try await actions.removeFromLowPriority(room)
                }
            }
        }
    }

    /// Adds `room` to Favourites, after every stored favourite (fresh orders spread over the range when none fits after
    /// them), or removes it.
    func setFavourite(_ room: RoomId, to favourite: Bool, in session: AccountSession) {
        let actions = session.actions
        let readers = session.surface.readers
        let recorded = { [weak self] in self?.statistics.pinsRecorded += 1 }
        session.ui.spawn { [weak self] ui in
            do {
                if !favourite {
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
                Log.ui.error("a pin could not be recorded: \(cases: error)")
                ui.inform(RoomAdminCopy.failure(.storage), on: self?.window)
            }
        }
    }

    /// Copies `room`'s `matrix.to` link, by its canonical alias or by its ID with the servers that route to it.
    func copyLink(of room: RoomId, in session: AccountSession) {
        let readers = session.surface.readers
        let user = session.surface.account.userId
        let links = session.surface.links
        session.ui.spawn { [weak self, weak session] ui in
            let alias = await Self.canonicalAlias(of: room, for: user, readers: readers)
            let via = alias == nil ? await links.permalinkServers(of: room) : []
            guard let self, let session, self.session === session, ui.isLive else { return }
            if self.pane.copyLink(Permalink.room(room, canonicalAlias: alias, via: via)) {
                self.statistics.conversationLinksCopied += 1
                self.showToast(.linkCopied)
            }
        }
    }

    /// Remove from List… on a removed or banned row where Forget is not offered: the remove alert (3.30), and only its
    /// Remove drops the room from the list and deletes its data on this Mac, with no request to the server (3.4.6).
    func confirmRemoveFromList(_ room: RoomId, named name: String, in session: AccountSession) {
        let question = Confirmation(
            message: L10n.sidebarRemoveFromListQuestion(name: name), detail: L10n.sidebarRemoveFromListDetail(),
            confirmTitle: L10n.sidebarRemoveFromListConfirm())
        session.ui.confirm(question, on: window) { [weak self, weak session] answer in
            guard case .confirmed = answer, let session else {
                return
            }
            self?.parts.conversations.forget(room, account: session.surface.key)
            let actions = session.actions
            session.ui.spawn { [weak self, weak session] ui in
                do {
                    try await actions.removeFromList(room)
                } catch {
                    Log.ui.error("a removal from the list could not be recorded: \(cases: error)")
                    ui.inform(RoomAdminCopy.failure(.storage), on: self?.window)
                    return
                }
                if let session, session.shownRoom == room {
                    session.showNoRoom()
                }
            }
        }
    }

    // MARK: Swipes

    /// The swipe actions of the sidebar row `row` (3.4.5), each under its menu item's fact: Mark as Read or Unread on
    /// the leading edge, Hide or Show Alerts and Leave on the trailing one; none on a held, knocked or invited row.
    func sidebarSwipes(for row: SidebarRow) -> [RowSwipe] {
        guard let session, lockedSlots.state == .active, case .room(let item, let section) = row, case .member = item.standing, section != .invitations else {
            return []
        }
        let commands = sidebarCommands(of: item, session: session)
        // Server-notice rooms refuse Leave. The existing menu can explain that refusal, but the swipe must not offer it.
        return item.section == .serverNotices ? commands.filter { $0.kind != .leave } : commands
    }

    /// The context menu and swipe strip share capability checks and dispatch, including the Leave confirmation.
    private func sidebarCommands(of item: RoomListItem, session: AccountSession) -> [RowSwipe] {
        let room = item.id
        let account = session.capabilities.current
        var swipes: [RowSwipe] = []
        if account.availability(of: .markRead) == .offered {
            let unread = Self.isUnread(item.badge)
            swipes.append(
                RowSwipe(unread ? .markRead : .markUnread) { [weak self] in
                    self?.setRead(room, to: unread, in: session)
                })
        }
        if account.availability(of: .setRoomNotificationLevel) == .offered {
            let hidden = item.alerts == .hidden
            swipes.append(
                RowSwipe(hidden ? .showAlerts : .hideAlerts) { [weak self] in
                    self?.setAlertsHidden(room, to: !hidden, in: session)
                })
        }
        if account.availability(of: .leave) == .offered {
            swipes.append(
                RowSwipe(.leave) { [weak self, weak session] in
                    guard let self, let session else {
                        return
                    }
                    self.confirmLeave(room, of: session)
                })
        }
        return swipes
    }

    // MARK: Dragging between sections

    /// Whether rooms may move between the sidebar's sections now: a full account (tags), and an open window.
    func sidebarRowsMayMove() -> Bool {
        guard let session, lockedSlots.state == .active else {
            return false
        }
        return session.capabilities.current.availability(of: .tagRoom) == .offered
    }

    /// Writes the tags of a row dropped into a section (3.4.7): into Favourites, a user tag or Low Priority, that tag
    /// with an order between the drop's neighbours (Favourites and Low Priority exclude each other, as Pin and Move to
    /// Low Priority do), the source section's tag removed where the row came from another tag section; into Rooms or
    /// Direct Messages, the source section's tag removed.
    func performDrop(_ drop: SidebarDrop) {
        guard let session, sidebarRowsMayMove() else {
            return
        }
        let items = session.listModel.content.items
        let carried = items.first { $0.id == drop.room }?.userTags ?? []
        let sourceTags = drop.source == drop.target ? [] : Self.tags(of: drop.source, carried: carried)
        let target = Self.tag(of: drop.target, among: items)
        let actions = session.actions
        let readers = session.surface.readers
        session.ui.spawn { [weak self] ui in
            do {
                var patches = sourceTags.filter { $0 != target }.map(TagPatch.remove)
                if let target {
                    let stored = try await readers.read { snapshot throws(StoreFailure) in
                        try ConversationMenuReads.ordered(under: target, of: try ConversationMenuReads.rooms(taggedWith: target, in: snapshot), in: snapshot)
                    }.value
                    let writes = SidebarDropOrder.writes(moving: drop.room, to: drop.place, among: stored.map { ($0.room, $0.order) })
                    for (other, order) in writes where other != drop.room {
                        try await actions.editTags(other, [.add(target, try Self.tagOrder(order))])
                    }
                    let own = try writes.first { $0.room == drop.room }.map { try Self.tagOrder($0.order) }
                    switch target {
                    case .favourite: patches.append(.remove(.lowPriority))
                    case .lowPriority: patches.append(.remove(.favourite))
                    default: break
                    }
                    patches.append(.add(target, own))
                }
                try await actions.editTags(drop.room, patches)
            } catch {
                Log.ui.error("a drop between sections could not be recorded: \(cases: error)")
                ui.inform(RoomAdminCopy.failure(.storage), on: self?.window)
            }
        }
    }

    /// The tags that put a room in `section`, of those the room carries: a user tag section's by its display name
    /// (a bare `work` and `u.work` are one section); none for a section that is no tag's.
    private static func tags(of section: SidebarSectionID, carried: [RowUserTag]) -> [TagName] {
        switch section {
        case .favourites: [.favourite]
        case .lowPriority: [.lowPriority]
        case .userTag(let name): carried.filter { $0.displayName == name }.map(\.name)
        case .invitations, .rooms, .subspace, .directMessages: []
        }
    }

    /// The tag a drop into `section` writes: the `u.` tag of a user tag section where the listed rooms carry one, else
    /// the name they carry, else `u.` and the name; none for a section that is no tag's.
    private static func tag(of section: SidebarSectionID, among items: [RoomListItem]) -> TagName? {
        switch section {
        case .favourites: return .favourite
        case .lowPriority: return .lowPriority
        case .userTag(let name):
            let names = items.flatMap(\.userTags).filter { $0.displayName == name }.map(\.name)
            return names.first { $0.wireValue.hasPrefix("u.") } ?? names.first ?? .unknown("u.\(name)")
        case .invitations, .rooms, .subspace, .directMessages: return nil
        }
    }

    /// A tag order of `value`, in [0, 1].
    private static func tagOrder(_ value: Double) throws -> TagOrder {
        try TagOrder(try JSONNumber("\(value)"))
    }

    /// Withdraws the request to join and returns to the conversation the person came from.
    func cancelRequest(_ room: RoomId, in session: AccountSession) {
        let actions = session.actions
        let navigation = navigationTicket
        session.ui.spawn { [weak self, weak session] ui in
            do {
                switch try await actions.leave(room) {
                case .left:
                    if let self, let session {
                        self.completeDeparture(from: room, in: session, navigation: navigation, toast: .joinRequestWithdrawn)
                    }
                case .refused(let refusal):
                    ui.inform(AppCopy.departureRefused(refusal, of: .leave), on: self?.window)
                case .stoppedWaiting:
                    break
                }
            } catch {
                Log.ui.error("a cancelled request could not be recorded: \(cases: error)")
            }
        }
    }

    /// After a withdrawn request or a declined invitation: removes `room` from this account's history, returns to the
    /// conversation before it when it is still shown and no newer navigation started, and shows an optional confirmation.
    func completeDeparture(from room: RoomId, in session: AccountSession, navigation: Int, toast: Toast?) {
        let account = session.surface.key
        histories[account]?.removeVisits(to: room)
        guard self.session === session else {
            return
        }
        if session.shownRoom == room, isCurrentNavigation(navigation) {
            if let previous = histories[account]?.current {
                showHistoryEntry(previous, direction: .back)
            } else {
                stepping = nil
                session.showNoRoom()
            }
        }
        if let toast { showToast(toast) }
    }

    // MARK: Building

    /// Whether a row's badge says its room has something unread or was marked unread.
    private static func isUnread(_ badge: RoomBadge) -> Bool {
        switch badge {
        case .highlight, .notify, .quiet, .markedUnread: true
        case .none, .notCounted: false
        }
    }

    /// A menu of `groups`, separated, leaving out empty groups.
    private static func menu(of groups: [[NSMenuItem]]) -> NSMenu? {
        let menu = NSMenu()
        for group in groups where !group.isEmpty {
            if !menu.items.isEmpty {
                menu.addItem(.separator())
            }
            group.forEach(menu.addItem)
        }
        return menu.items.isEmpty ? nil : menu
    }
}

/// A level of a sidebar row's notification section: the row's room, the level, and the room's level when the menu was
/// built.
final class RowLevelChoice {
    let room: RoomId
    let level: DetailsNotificationLevel
    /// The room's level when the menu was built.
    let current: DetailsNotificationLevel

    init(room: RoomId, level: DetailsNotificationLevel, current: DetailsNotificationLevel) {
        self.room = room
        self.level = level
        self.current = current
    }
}

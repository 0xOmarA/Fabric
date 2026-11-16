internal import AppKit
internal import FabricAccount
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
/// Fabric's items, and a section header's Mark All as Read; with the Tags › submenu, which the row's menu, Conversation ›
/// Tags and the header's ⋯ copy all fill from `tagsMenu(of:in:)`, the one list of the account's user tags. Every item acts
/// on the row's own room, whatever the window shows; an item whose fact does not hold is left out, never disabled, and a
/// separator with nothing after it goes too.
extension MainWindowController {
    /// The context menu of the sidebar row `row`: a room's or a section header's; nil for a row that has none.
    func sidebarMenu(for row: SidebarRow) -> NSMenu? {
        guard let session, lockedSlots.state == .active else {
            return nil
        }
        switch row {
        case .room(let item, let section): return roomMenu(of: item, in: section, session: session)
        case .header(let header): return sectionMenu(of: header.section, session: session)
        }
    }

    // MARK: A room's menu

    /// A room row's menu: joined, held (left, removed or banned) or knocked, each as 3.4.5 lists it.
    private func roomMenu(of item: RoomListItem, in section: SidebarSectionID, session: AccountSession) -> NSMenu? {
        let room = item.id
        let account = session.capabilities.current
        var groups: [[NSMenuItem]] = []
        switch item.standing {
        case .member:
            guard section != .invitations else {
                return nil
            }
            var first: [NSMenuItem] = []
            let tags = account.availability(of: .tagRoom) == .offered
            if tags {
                let favourite = section == .favourites
                first.append(
                    DetailsMenuItem(title: favourite ? L10n.headerRemoveFromFavourites() : L10n.headerAddToFavourites()) { [weak self] in
                        self?.setFavourite(room, to: !favourite, in: session)
                    })
            }
            if account.availability(of: .markRead) == .offered {
                let unread = Self.isUnread(item.badge)
                first.append(
                    DetailsMenuItem(title: unread ? L10n.menuMarkAsRead() : L10n.menuMarkAsUnread()) { [weak self] in
                        self?.setRead(room, to: unread, in: session)
                    })
            }
            if account.availability(of: .setRoomNotificationLevel) == .offered {
                let hidden = item.alerts == .hidden
                first.append(
                    DetailsMenuItem(title: hidden ? L10n.menuShowAlerts() : L10n.menuHideAlerts()) { [weak self] in
                        self?.setAlertsHidden(room, to: !hidden, in: session)
                    })
            }
            groups.append(first)
            if tags {
                let low = section == .lowPriority
                let lowItem = DetailsMenuItem(title: low ? L10n.menuRemoveFromLowPriority() : L10n.menuMoveToLowPriority()) { [weak self] in
                    self?.setLowPriority(room, to: !low, in: session)
                }
                let tagsItem = NSMenuItem(title: L10n.menuTags(), action: nil, keyEquivalent: "")
                tagsItem.submenu = tagsMenu(of: room, in: session)
                groups.append([lowItem, tagsItem])
            }
            groups.append([copyLinkItem(room, session: session), viewDetailsItem(room, session: session)])
            if account.availability(of: .leave) == .offered {
                let leave = DetailsMenuItem(title: L10n.menuLeaveConversation()) { [weak self, weak session] in
                    guard let self, let session else {
                        return
                    }
                    self.confirmLeave(room, of: session)
                }
                leave.drawsAsDestructive()
                groups.append([leave])
            }
        case .held:
            var last: [NSMenuItem] = []
            if account.availability(of: .forget) == .offered {
                let forget = DetailsMenuItem(title: L10n.menuForgetConversation()) { [weak self, weak session] in
                    guard let self, let session else {
                        return
                    }
                    self.confirmForget(room, named: RoomListText.title(item.title, locale: self.parts.locale), in: session)
                }
                forget.drawsAsDestructive()
                last.append(forget)
            }
            groups = [[copyLinkItem(room, session: session)], last]
        case .knocked:
            let cancel = DetailsMenuItem(title: L10n.sidebarCancelRequest()) { [weak self, weak session] in
                guard let session else {
                    return
                }
                self?.cancelRequest(room, in: session)
            }
            groups = [[cancel], [copyLinkItem(room, session: session)]]
        }
        return Self.menu(of: groups)
    }

    /// Copy Link to Conversation for `room`.
    private func copyLinkItem(_ room: RoomId, session: AccountSession) -> NSMenuItem {
        DetailsMenuItem(title: L10n.menuCopyConversationLink()) { [weak self, weak session] in
            guard let session else {
                return
            }
            self?.copyLink(of: room, in: session)
        }
    }

    /// View Details for `room`: the conversation shown with its details open, as Slack's View channel details.
    private func viewDetailsItem(_ room: RoomId, session: AccountSession) -> NSMenuItem {
        DetailsMenuItem(title: L10n.sidebarViewDetails()) { [weak self, weak session] in
            guard let self, let session else {
                return
            }
            session.open(room, origin: .pointer)
            self.openDetails(of: room, in: session, shownOnly: false)
        }
    }

    // MARK: A section's menu

    /// A section header's menu: Mark All as Read while one of its rooms is unread.
    private func sectionMenu(of section: SidebarSectionID, session: AccountSession) -> NSMenu? {
        guard session.capabilities.current.availability(of: .markRead) == .offered else {
            return nil
        }
        let unread = session.list.rows.compactMap { row -> RoomId? in
            guard case .room(let item, let rowSection) = row, rowSection == section, item.standing == .member, Self.isUnread(item.badge) else {
                return nil
            }
            return item.id
        }
        guard !unread.isEmpty else {
            return nil
        }
        let markAll = DetailsMenuItem(title: L10n.sidebarMarkAllAsRead()) { [weak self, weak session] in
            guard let session else {
                return
            }
            for room in unread {
                self?.setRead(room, to: true, in: session)
            }
        }
        return Self.menu(of: [[markAll]])
    }

    // MARK: Tags

    /// The Tags › submenu of `room`: the account's user tags as the list knows them, by name, each checked where the
    /// room has it and toggling it; then New Tag…, which asks for a name and tags the room with it.
    func tagsMenu(of room: RoomId, in session: AccountSession) -> NSMenu {
        let menu = NSMenu(title: L10n.menuTags())
        let items = session.listModel.content.items
        let own = Set(items.first { $0.id == room }?.userTags.map(\.name) ?? [])
        var known: [TagName: String] = [:]
        for tag in items.flatMap(\.userTags) where known[tag.name] == nil {
            known[tag.name] = tag.displayName
        }
        for (name, title) in known.sorted(by: { $0.value.localizedStandardCompare($1.value) == .orderedAscending }) {
            let tagged = own.contains(name)
            let item = DetailsMenuItem(title: title) { [weak self, weak session] in
                guard let session else {
                    return
                }
                self?.setTag(name, on: room, to: !tagged, in: session)
            }
            item.state = tagged ? .on : .off
            menu.addItem(item)
        }
        if !menu.items.isEmpty {
            menu.addItem(.separator())
        }
        menu.addItem(
            DetailsMenuItem(title: L10n.menuNewTag()) { [weak self, weak session] in
                guard let session else {
                    return
                }
                self?.askNewTag(for: room, in: session)
            })
        return menu
    }

    /// Tags › of the shown conversation, as Conversation › Tags and the header's ⋯ copy show it; nil without one.
    func shownTagsMenu() -> NSMenu? {
        guard let session, let room = session.shownRoom, case .joined = conversation else {
            return nil
        }
        return tagsMenu(of: room, in: session)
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

    /// Asks for a tag's name, then tags `room` with it (`u.` and the name, `room_tagging.md`).
    private func askNewTag(for room: RoomId, in session: AccountSession) {
        let question = Confirmation(message: L10n.sidebarNewTagQuestion(), detail: L10n.sidebarNewTagDetail(), confirmTitle: L10n.sidebarNewTagConfirm())
        session.ui.askForText(question, placeholder: L10n.sidebarNewTagPlaceholder(), initial: "", on: window) { [weak self, weak session] answer in
            guard case .confirmed(let name) = answer, !name.isEmpty, let session else {
                return
            }
            self?.setTag(.unknown("u.\(name)"), on: room, to: true, in: session)
        }
    }

    // MARK: Acting on a room

    /// Adds or removes the user tag `tag` of `room`.
    func setTag(_ tag: TagName, on room: RoomId, to tagged: Bool, in session: AccountSession) {
        let actions = session.actions
        session.ui.spawn { [weak self] ui in
            do {
                if tagged {
                    try await actions.addTag(room, tag)
                } else {
                    try await actions.removeTag(room, tag)
                }
            } catch {
                Log.ui.error("a tag change could not be recorded: \(cases: error)")
                ui.inform(RoomAdminCopy.failure(.storage), on: self?.window)
            }
        }
    }

    /// Marks `room` read (its receipt and read marker at its newest event, every thread included) or unread.
    func setRead(_ room: RoomId, to read: Bool, in session: AccountSession) {
        let actions = session.actions
        session.ui.spawn { [weak self] ui in
            await PressRecording.record(read ? .markRead : .markUnread, inform: { ui.inform($0, on: self?.window) }) { () throws(CommandSubmitFailure) in
                if read {
                    try await actions.markRead(room)
                } else {
                    try await actions.markUnread(room)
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
        session.ui.spawn { [weak self] _ in
            let alias = await Self.canonicalAlias(of: room, for: user, readers: readers)
            let via = alias == nil ? await links.permalinkServers(of: room) : []
            guard let self else {
                return
            }
            self.pane.pasteboard.clearContents()
            self.pane.pasteboard.setString(Permalink.room(room, canonicalAlias: alias, via: via), forType: .string)
            self.statistics.conversationLinksCopied += 1
        }
    }

    /// Cancel Request on a knocked row: withdraws the request to join (a leave over the knock).
    private func cancelRequest(_ room: RoomId, in session: AccountSession) {
        let actions = session.actions
        session.ui.spawn { [weak self] ui in
            do {
                if case .refused(let refusal) = try await actions.leave(room) {
                    ui.inform(AppCopy.departureRefused(refusal, of: .leave), on: self?.window)
                }
            } catch {
                Log.ui.error("a cancelled request could not be recorded: \(cases: error)")
            }
        }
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

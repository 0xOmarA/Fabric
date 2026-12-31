internal import AppKit
internal import FabricAccount
internal import FabricAPI
internal import FabricComponents
internal import FabricCore
internal import FabricPresentation
internal import FabricUI

extension MainWindowController {
    /// Installs the main window's navigation keys with their current assignments.
    func installNavigationShortcuts(on window: ShellWindow) {
        let dispatcher = window.shortcuts
        /// Adds a command with the same gate for a key press and the corresponding menu item.
        func register(
            _ command: ShortcutCommand,
            inRegion: @escaping (MainWindowController) -> Bool = { _ in true },
            enabled: ((MainWindowController) -> Bool)? = nil,
            perform: @escaping (MainWindowController) -> Void
        ) {
            dispatcher.register(command, isInScope: { [weak self, weak window] in
                guard let self, let window, !window.isUnderSheet, inRegion(self) else { return false }
                switch command.scope {
                case .sidebar: return self.focusedRegion == .list && !self.activityHasListFocus
                case .sidebarDivider: return window.firstResponder === self.shell.sidebarDivider
                case .conversationTabs:
                    guard let responder = window.firstResponder as? NSView else { return false }
                    return self.header.tabs.contains { responder === $0 || responder.isDescendant(of: $0) }
                default: return true
                }
            }, isEnabled: { [weak self] in
                guard let self else { return false }
                return enabled?(self) ?? self.canPerform(.home)
            }, perform: { [weak self] in
                if let self { perform(self) }
            })
        }

        register(NavigationShortcuts.switcher, enabled: { $0.canPerform(.search) }) { owner in
            owner.searchField.beginJump { owner.focus.focus(.searchField) }
        }
        register(NavigationShortcuts.people, enabled: { $0.canPerform(.search) && $0.search != nil }) { owner in
            owner.perform(.search)
            owner.openSearch("", showing: .people)
        }
        register(NavigationShortcuts.status, enabled: \.offersShortcutStatus) { $0.openStatusSettings(nil) }
        // A thread or inspector sits farther right than the conversation
        // beside Activity, DMs or search. Close one visible pane per press.
        register(NavigationShortcuts.closeRightCard, enabled: {
            $0.split.isRightCardShown || (!$0.coversConversation && !$0.header.closeControl.isHiddenOrHasHiddenAncestor)
        }) { owner in
            if owner.split.isRightCardShown { owner.closeRightCard() }
            else { owner.closeBesideCard() }
        }
        register(NavigationShortcuts.details, enabled: { $0.canPerform(.roomInfo) }) { $0.perform(.roomInfo) }
        register(NavigationShortcuts.allUnreads) { $0.openAllUnreads() }
        register(NavigationShortcuts.nextSection, enabled: { !$0.regionTargets().isEmpty }) { _ = $0.cycleRegions(.forward) }
        register(NavigationShortcuts.previousSection, enabled: { !$0.regionTargets().isEmpty }) { _ = $0.cycleRegions(.backward) }
        register(NavigationShortcuts.help, enabled: { $0.canPerform(.help) }) { $0.perform(.help) }
        register(NavigationShortcuts.showSpaces, enabled: \.hasNavigationSpaces) { $0.toggleWorkspaceSwitcher() }
        register(NavigationShortcuts.previousSpace, enabled: \.hasNavigationSpaces) { $0.stepSpace(by: -1) }
        register(NavigationShortcuts.nextSpace, enabled: \.hasNavigationSpaces) { $0.stepSpace(by: 1) }
        // Menu validation can still describe the surface we just left. Use the
        // same command and current window checks as the menu before moving focus.
        register(WindowShortcuts.newMessage, enabled: { $0.canPerform(.newMessage) }) { $0.perform(.newMessage) }
        register(WindowShortcuts.threads, enabled: { $0.canPerform(.threads) }) { $0.perform(.threads) }
        register(WindowShortcuts.messagesScope, enabled: { $0.canPerform(.home) }) { $0.perform(.home) }
        register(WindowShortcuts.peopleFilter, enabled: { $0.canPerform(.directMessages) }) { $0.perform(.directMessages) }
        register(WindowShortcuts.activityInbox, enabled: { $0.canPerform(.activityInbox) }) { $0.perform(.activityInbox) }
        register(WindowShortcuts.mentionsFilter, enabled: { $0.canPerform(.activityInbox) }) { $0.showMentionsView() }
        for (offset, command) in NavigationShortcuts.railMovement {
            register(command, enabled: { $0.canPerform(.activityInbox) }) { $0.stepRailDestination(by: offset) }
        }
        register(NavigationShortcuts.previousTab, enabled: \.offersConversationTabs) { $0.stepConversationTab(by: -1) }
        register(NavigationShortcuts.nextTab, enabled: \.offersConversationTabs) { $0.stepConversationTab(by: 1) }
        for (tab, command) in NavigationShortcuts.tabs {
            register(command, enabled: { $0.offersConversationTabs && $0.header.shows(tab) }) { $0.chooseTab(tab) }
        }
        register(NavigationShortcuts.allSections, enabled: { $0.session?.list.hasSidebarSections == true }) {
            $0.session?.list.toggleAllSidebarSections()
        }
        register(NavigationShortcuts.notificationsMenu, enabled: { !$0.header.bell.isHidden && $0.header.bell.isEnabled }) {
            $0.header.bell.performClick(nil)
        }
        register(NavigationShortcuts.conversationActions, enabled: { !$0.header.more.isHidden && $0.header.more.isEnabled }) {
            $0.header.more.performClick(nil)
        }
        for action in NavigationShortcuts.SpaceAction.allCases {
            register(action.command, enabled: { $0.spaceForShortcut != nil }) { $0.performSpaceShortcut(action) }
        }
        register(NavigationShortcuts.members, enabled: { $0.canPerform(.roomInfo) }) { $0.showDetailsMembers() }
        register(NavigationShortcuts.addAccount, enabled: { $0.signInPage == nil }) { $0.addAccountFromMenu(nil) }
        register(NavigationShortcuts.accountSettings) { $0.openAccountsSettings(nil) }
        register(NavigationShortcuts.ownProfile) { $0.viewOwnProfile(nil) }
        register(NavigationShortcuts.onlineVisibility, enabled: \.offersShortcutPresence) { $0.toggleShowOnline(nil) }
        register(NavigationShortcuts.signOut) { $0.openDepartureSettings(nil) }
        for (menu, command) in NavigationShortcuts.railMenus {
            register(command, enabled: { $0.shell.rail.canOpenShortcutMenu(menu) }) { $0.shell.rail.openShortcutMenu(menu) }
        }
        register(NavigationShortcuts.lastHome) { owner in
            owner.chooseConversationList(.home)
            owner.followListScope()
        }
        register(NavigationShortcuts.filterMenu, enabled: { $0.session?.list.header.filter.isEnabled == true }) {
            $0.session?.list.openSidebarFilter()
        }
        for (direction, command) in NavigationShortcuts.sidebarResize {
            register(command, enabled: { $0.split.canResizeList(by: direction) }) { owner in
                owner.split.resizeList(by: direction)
                owner.parts.poster.post(.valueChanged, for: owner.shell.sidebarDivider)
            }
        }
        register(NavigationShortcuts.filterTags, enabled: { $0.session?.list.offersTagFilterShortcut == true }) {
            $0.session?.list.openTagFilter()
        }
        register(NavigationShortcuts.unreadMention, enabled: { $0.session?.list.offersUnreadMentionShortcut == true }) {
            $0.session?.list.scrollToUnreadMentionFromShortcut()
        }
        register(NavigationShortcuts.updateSidebar, enabled: { $0.session?.list.table.onUpdateOrder != nil }) {
            $0.session?.list.table.onUpdateOrder?()
        }
        register(NavigationShortcuts.sidebarContextMenu, enabled: { $0.sidebarShortcutMenu() != nil }) { owner in
            if let menu = owner.sidebarShortcutMenu() { owner.session?.list.openShortcutMenu(menu) }
        }
        for action in NavigationShortcuts.SidebarAction.allCases {
            register(action.command, enabled: { $0.sidebarShortcutItem(action) != nil }) { $0.performSidebarShortcut(action) }
        }
        register(NavigationShortcuts.openSidebarRow, inRegion: \.sidebarTableHasFocus, enabled: { $0.session?.list.rowUnderShortcutCursor != nil }) {
            _ = $0.session?.list.openUnderCursor()
        }
        for (step, command) in NavigationShortcuts.sidebarMovement {
            register(command, inRegion: \.sidebarTableHasFocus, enabled: { $0.session?.list.rows.isEmpty == false }) {
                $0.session?.list.stepShortcutCursor(step)
            }
        }
        for (disclosure, command) in NavigationShortcuts.sidebarDisclosure {
            register(command, inRegion: \.sidebarTableHasFocus, enabled: { $0.session?.list.canDisclose(disclosure) == true }) {
                _ = $0.session?.list.disclose(disclosure)
            }
        }
    }

    /// List navigation keys reach the rows, leaving controls elsewhere in the sidebar to act on their own keys.
    private var sidebarTableHasFocus: Bool {
        session?.list.table.keyboardFocus == .focused
    }

    /// The profile menu offers the Status field only to full accounts on a server offering presence.
    private var offersShortcutStatus: Bool {
        guard let session, canPerform(.home), session.capabilities.current.tokenAccess != .guest else { return false }
        return Self.profilePresence(session.settings.presence.showOnline).offered
    }

    /// Whether the profile menu currently enables the presence checkmark.
    private var offersShortcutPresence: Bool {
        guard let session, canPerform(.home) else { return false }
        let presence = Self.profilePresence(session.settings.presence.showOnline)
        return presence.offered && presence.isKnown
    }

    /// Distinct signed-in accounts take precedence as workspaces. A single account uses its top-level spaces.
    var usesAccountWorkspaces: Bool {
        signInPage == nil && signedInAccounts.count > 1
    }

    /// The hover card and the View menu name the same workspace slots.
    var accountCaptions: [AccountCaption] {
        let opened = openedSessions()
        return AccountCaption.list(signedInAccounts.map { row in
            let name = opened.first { $0.surface.key == row.key }?.ownName.map(MenuText.name)
            return (row.userId, name ?? row.userId.rawValue)
        })
    }

    /// The titles of the available workspace slots, as displayed by the existing View menu.
    var workspaceShortcutNames: [String] {
        if usesAccountWorkspaces {
            return accountCaptions.prefix(SpaceSlot.allCases.count).map(\.choice)
        }
        guard let session else { return [] }
        return session.rail.displayed.indices.prefix(SpaceSlot.allCases.count).compactMap(session.rail.title(at:))
    }

    /// Chooses a workspace by the same order as the account menu or joined spaces rail.
    func selectWorkspaceSlot(_ slot: SpaceSlot) {
        let index = slot.rawValue - 1
        if usesAccountWorkspaces, signedInAccounts.indices.contains(index) {
            switchToAccount(signedInAccounts[index].key)
        } else {
            session?.selectSpace(slot)
        }
    }

    /// Whether a workspace operation has an account or space to act on.
    private var hasNavigationSpaces: Bool {
        usesAccountWorkspaces || (canPerform(.home) && session?.rail.displayed.isEmpty == false)
    }

    /// Opens the account picker or toggles the pinned region of joined spaces.
    private func toggleWorkspaceSwitcher() {
        if usesAccountWorkspaces {
            shell.rail.openShortcutMenu(.account)
        } else {
            shell.rail.toggleSpacesForShortcut()
        }
    }

    /// Selects an adjacent workspace, wrapping in the user-facing order.
    private func stepSpace(by offset: Int) {
        if usesAccountWorkspaces {
            let current = session?.surface.key ?? storePageAccount
            let index = signedInAccounts.firstIndex { $0.key == current }
            switchToAccount(signedInAccounts[workspaceIndex(from: index, by: offset, count: signedInAccounts.count)].key)
            return
        }
        guard let session else { return }
        let spaces = session.rail.displayed
        guard !spaces.isEmpty else { return }
        let current = spaces.firstIndex { $0.id == session.rail.chosen }
        let next = workspaceIndex(from: current, by: offset, count: spaces.count)
        session.chooseScope(.space(spaces[next].id))
    }

    /// The adjacent position, using the nearest end when no workspace is selected.
    private func workspaceIndex(from current: Int?, by offset: Int, count: Int) -> Int {
        current.map { ($0 + offset + count) % count } ?? (offset > 0 ? 0 : count - 1)
    }

    private var activityHasListFocus: Bool {
        session?.listView.tab == .mentions && activityInbox?.ownsKeyboardFocus == true
    }

    private func stepRailDestination(by offset: Int) {
        guard let session else { return }
        let tabs = RailTab.allCases
        let current = tabs.firstIndex(of: session.railSelection.tab) ?? 0
        let next = tabs[(current + offset + tabs.count) % tabs.count]
        if next == .mentions {
            showActivityView()
        } else {
            session.chooseView(next)
            followListScope()
            focus.focus(.roomList)
        }
    }

    /// Selects an adjacent conversation tab, skipping tabs the header doesn't offer.
    private func stepConversationTab(by offset: Int) {
        let tabs = HeaderTab.allCases.filter(header.shows)
        guard let current = tabs.firstIndex(of: shownTab) else { return }
        chooseTab(tabs[(current + offset + tabs.count) % tabs.count])
    }
}

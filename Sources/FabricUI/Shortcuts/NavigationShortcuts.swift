internal import AppKit
internal import FabricStrings

/// Window and sidebar commands supplied by the navigation controller.
nonisolated package enum NavigationShortcuts {
    /// Opens Fabric Help with the Help function key.
    package static let help = ShortcutCommand(
        "navigation.help", title: .menuFabricHelp, keys: [MenuKeyEquivalent(function(NSF1FunctionKey), [])], scope: .window, slackRows: [16])

    /// Opens the conversation suggestions in the toolbar.
    package static let switcher = command(
        "switcher", .shortcutConversationSwitcher, [MenuKeyEquivalent("k", [.command]), MenuKeyEquivalent("t", [.command])],
        rows: [100], menu: .conversation)

    /// Opens the people results of the account's search.
    package static let people = command("people", .shortcutBrowsePeople, [MenuKeyEquivalent("e", [.command, .shift])], rows: [20])

    /// Opens the status field of the current account.
    package static let status = command("status", .profileMenuStatus, [MenuKeyEquivalent("y", [.command, .shift])], rows: [3])

    /// Closes the right card.
    package static let closeRightCard = command("closeRightCard", .shortcutCloseRightCard, [MenuKeyEquivalent(".", [.command])], rows: [6])

    /// Opens the conversation's details.
    package static let details = command("details", .headerConversationDetails, [MenuKeyEquivalent("i", [.command, .shift])], rows: [35])

    /// Opens Home with only unread conversations.
    package static let allUnreads = ShortcutCommand(
        "navigation.allUnreads", title: .key(.shortcutAllUnreads), keys: [MenuKeyEquivalent("a", [.command, .shift])],
        scope: .window, slackRows: [42], action: .fabric(.showAllUnreads, tag: 0), trace: .feature("Mark as Unread"))

    /// Moves focus to the next section.
    package static let nextSection = command(
        "nextSection", .shortcutNextSection,
        [MenuKeyEquivalent(function(NSF6FunctionKey), []), MenuKeyEquivalent(MenuKeyEquivalent.rightArrow, [.command, .control])], rows: [36, 120])

    /// Moves focus to the previous section.
    package static let previousSection = command(
        "previousSection", .shortcutPreviousSection,
        [MenuKeyEquivalent(function(NSF6FunctionKey), [.shift]), MenuKeyEquivalent(MenuKeyEquivalent.leftArrow, [.command, .control])], rows: [37, 121])

    /// Toggles the same workspace rail region the space tiles occupy.
    package static let showSpaces = command("showSpaces", .shortcutToggleSpaces, [MenuKeyEquivalent("s", [.command, .shift])], rows: [47])

    /// Switches to the previous space in rail order.
    package static let previousSpace = command("previousSpace", .shortcutPreviousSpace, [MenuKeyEquivalent("\t", [.control, .shift])], rows: [48])

    /// Switches to the next space in rail order.
    package static let nextSpace = command("nextSpace", .shortcutNextSpace, [MenuKeyEquivalent("\t", [.control])], rows: [49])

    /// Moves to the preceding conversation tab.
    package static let previousTab = command("previousTab", .shortcutPreviousTab, [])

    /// Moves to the following conversation tab.
    package static let nextTab = command(
        "nextTab", .shortcutNextTab, [])

    /// The main navigation rail has its own shortcuts, leaving custom conversation-tab bindings in place.
    package static let railMovement: [(Int, ShortcutCommand)] = [
        (-1, command("previousRail", .activityInboxPreviousDestination, [MenuKeyEquivalent(MenuKeyEquivalent.pageUp, [.control])], rows: [51])),
        (1, command("nextRail", .activityInboxNextDestination, [MenuKeyEquivalent(MenuKeyEquivalent.pageDown, [.control])], rows: [52])),
    ]

    /// The conversation tabs in the order their header shows them.
    package static let tabs: [(HeaderTab, ShortcutCommand)] = [
        (.messages, ShortcutCommand(
            "navigation.messagesTab", title: .shortcutMessagesTab, keys: [],
            scope: .conversationTabs, slackRows: [53], menu: .view)),
        (.threads, command("threadsTab", .shortcutThreadsTab, [], rows: [53])),
        (.pins, command("pinsTab", .shortcutPinsTab, [], rows: [53])),
        (.files, command("filesTab", .shortcutFilesTab, [], rows: [53])),
    ]

    /// Toggles all sidebar sections.
    package static let allSections = ShortcutCommand(
        "navigation.allSections", title: .shortcutAllSidebarSections, keys: [], scope: .sidebar,
        slackRows: [38], menu: .view, pointerDefault: .click(.option))

    /// Opens the conversation member list from the facepile.
    package static let members = command("members", .menuMembers, [])

    /// A direct route to the account menu's add action.
    package static let addAccount = command("addAccount", .accountMenuAddAccount, [], menu: .application)

    /// Opens the current account's settings.
    package static let accountSettings = command("accountSettings", .shortcutAccountSettings, [], menu: .application)

    /// Opens the signed-in person's profile.
    package static let ownProfile = command("ownProfile", .profileMenuViewProfile, [], menu: .application)

    /// Toggles the signed-in person's presence visibility.
    package static let onlineVisibility = command("onlineVisibility", .profileMenuShowOnline, [], menu: .application)

    /// Opens the sign-out confirmation route in account settings.
    package static let signOut = command("signOut", .profileMenuSignOut, [], menu: .application)

    /// Opens the three popup menus already offered in the rail.
    package static let railMenus: [(RailMenu, ShortcutCommand)] = [
        (.account, command("accountMenu", .shortcutAccountMenu, [], menu: .application)),
        (.create, command("createMenu", .shortcutCreateMenu, [], menu: .file)),
        (.profile, command("profileMenu", .shortcutProfileMenu, [], menu: .application)),
    ]

    /// The popup menus offered on the rail.
    package enum RailMenu: Sendable {
        /// The account picker.
        case account
        /// The create menu.
        case create
        /// The profile menu.
        case profile
    }

    /// Returns to the last scope of Home through the rail's Home action.
    package static let lastHome = command("lastHome", .shortcutLastHome, [])

    /// Opens the sidebar filter menu.
    package static let filterMenu = sidebar("filterMenu", .shortcutSidebarFilter)

    /// Opens the sidebar cursor's row or toggles its section.
    package static let openSidebarRow = ShortcutCommand(
        "navigation.openSidebarRow", title: .shortcutOpenSidebarRow, keys: [MenuKeyEquivalent("\r", []), MenuKeyEquivalent("\u{3}", [])],
        scope: .sidebar, slackRows: [124], menu: .view)

    /// The room list's cursor actions.
    package static let sidebarMovement: [(RowStep, ShortcutCommand)] = [
        (.up, ShortcutCommand(
            "navigation.sidebarUp", title: .shortcutSidebarPreviousRow, keys: [MenuKeyEquivalent(MenuKeyEquivalent.upArrow, [])],
            scope: .sidebar, slackRows: [123], menu: .view)),
        (.down, ShortcutCommand(
            "navigation.sidebarDown", title: .shortcutSidebarNextRow, keys: [MenuKeyEquivalent(MenuKeyEquivalent.downArrow, [])],
            scope: .sidebar, slackRows: [123], menu: .view)),
    ]

    /// The room list's section disclosure actions.
    package static let sidebarDisclosure: [(SectionDisclosure, ShortcutCommand)] = [
        (.expand, sidebar("expandSidebarSection", .shortcutExpandSidebarSection)),
        (.collapse, sidebar("collapseSidebarSection", .shortcutCollapseSidebarSection)),
    ]

    /// The focused sidebar's contextual menu items. Each reuses the item built for the current row.
    package enum SidebarAction: String, CaseIterable, Sendable {
        /// details in the focused row or section.
        case details
        /// copyLink in the focused row or section.
        case copyLink
        /// favourite in the focused row or section.
        case favourite
        /// lowPriority in the focused row or section.
        case lowPriority
        /// alerts in the focused row or section.
        case alerts
        /// tagMenu in the focused row or section.
        case tagMenu
        /// newTag in the focused row or section.
        case newTag
        /// leave in the focused row or section.
        case leave
        /// forget in the focused row or section.
        case forget
        /// remove in the focused row or section.
        case remove
        /// cancelRequest in the focused row or section.
        case cancelRequest
        /// decline in the focused row or section.
        case decline
        /// block in the focused row or section.
        case block
        /// declineAll in the focused row or section.
        case declineAll
        /// readSection in the focused row or section.
        case readSection

        /// The configurable command for this menu action.
        package var command: ShortcutCommand {
            let title: L10nKey = switch self {
            case .details: .sidebarViewDetails
            case .copyLink: .menuCopyConversationLink
            case .favourite: .menuPin
            case .lowPriority: .menuMoveToLowPriority
            case .alerts: .menuHideAlerts
            case .tagMenu: .listFilterTags
            case .newTag: .menuNewTag
            case .leave: .menuLeaveConversation
            case .forget: .menuForgetConversation
            case .remove: .menuRemoveFromList
            case .cancelRequest: .sidebarCancelRequest
            case .decline: .shortcutSidebarDecline
            case .block: .invitationBlock
            case .declineAll: .invitationsDeclineAll
            case .readSection: .sidebarMarkAllAsRead
            }
            return sidebar("sidebar.\(rawValue)", title)
        }
    }

    /// Opens the custom tag filter list.
    package static let filterTags = sidebar("filterTags", .listFilterTags)

    /// Scrolls the sidebar to the unread mention indicated by its capsule.
    package static let unreadMention = sidebar("unreadMention", .shortcutUnreadMention)

    /// Applies the sidebar order after the keyboard cursor has paused reordering.
    package static let updateSidebar = sidebar("updateSidebar", .roomListUpdate)

    /// Opens the selected row's context menu at its row.
    package static let sidebarContextMenu = sidebar("sidebarContextMenu", .shortcutSidebarContextMenu)

    /// Opens the shown conversation's notifications menu.
    package static let notificationsMenu = command("notificationsMenu", .headerAlerts, [])

    /// Opens the shown conversation's actions menu.
    package static let conversationActions = command("conversationActions", .shortcutConversationActions, [], menu: .conversation)

    /// A control offered by the current space's context menu.
    package enum SpaceAction: String, CaseIterable, Sendable {
        /// Open the space's details.
        case details
        /// Browse its conversations.
        case browse
        /// Invite people to the space.
        case invite
        /// Add conversations to the space.
        case add
        /// Open the space's settings.
        case settings
        /// Offer to leave the space.
        case leave

        /// The configurable command for this contextual action.
        package var command: ShortcutCommand {
            let title: L10nKey = switch self {
            case .details: .menuSpaceDetails
            case .browse: .spaceMenuBrowse
            case .invite: .detailsInvitePeople
            case .add: .detailsAddConversations
            case .settings: .spaceMenuSettings
            case .leave: .detailsLeaveSpace
            }
            return NavigationShortcuts.command("space.\(rawValue)", title, [])
        }
    }

    /// Moves the focusable sidebar divider in the indicated direction.
    package static let sidebarResize: [(Int, ShortcutCommand)] = [
        (-1, ShortcutCommand(
            "navigation.narrowSidebar", title: .shortcutNarrowSidebar, keys: [MenuKeyEquivalent(MenuKeyEquivalent.leftArrow, [])],
            scope: .sidebarDivider, slackRows: [5], menu: .view)),
        (1, ShortcutCommand(
            "navigation.widenSidebar", title: .shortcutWidenSidebar, keys: [MenuKeyEquivalent(MenuKeyEquivalent.rightArrow, [])],
            scope: .sidebarDivider, slackRows: [5], menu: .view)),
    ]

    /// The scope's commands.
    package static let commands = [
        help, switcher, people, status, closeRightCard, details, allUnreads, nextSection, previousSection, showSpaces,
        previousSpace, nextSpace, previousTab, nextTab, allSections, members, addAccount, accountSettings, ownProfile,
        onlineVisibility, signOut, lastHome, filterMenu, openSidebarRow, filterTags, unreadMention, updateSidebar, sidebarContextMenu, notificationsMenu, conversationActions,
    ] + railMovement.map(\.1) + tabs.map(\.1) + railMenus.map(\.1) + sidebarMovement.map(\.1) + sidebarDisclosure.map(\.1) + SidebarAction.allCases.map(\.command) + SpaceAction.allCases.map(\.command) + sidebarResize.map(\.1)

    /// A window command with a name and a place in the menu bar.
    private static func command(
        _ id: String, _ title: L10nKey, _ keys: [MenuKeyEquivalent], rows: [Int] = [], menu: MenuRole = .view
    ) -> ShortcutCommand {
        ShortcutCommand("navigation.\(id)", title: title, keys: keys, scope: .window, slackRows: rows, menu: menu)
    }

    /// A command scoped to the room list.
    private static func sidebar(_ id: String, _ title: L10nKey) -> ShortcutCommand {
        ShortcutCommand("navigation.\(id)", title: title, keys: [], scope: .sidebar, menu: .view)
    }

    /// AppKit's Unicode character for the given function key.
    private static func function(_ key: Int) -> String {
        String(UnicodeScalar(UInt32(key)).map(Character.init) ?? " ")
    }
}

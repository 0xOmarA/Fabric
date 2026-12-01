/// A command the main window's shell carries out itself (DESIGN.md 3.29, ES 1.8.8): the menu bar's actions that W14.3's
/// responder answers, and the inspector commands the Details panel and the checks start.
///
/// The shell's `ShellMenuResponder` maps each `FabricMenuActions` action it answers to one of these, so the window's
/// controller decides in one place when a command applies and what it does, and a check can drive a command without a
/// menu item.
nonisolated package enum MenuCommand: Sendable, Hashable {
    /// Fabric › Settings….
    case settings
    /// File › New Message.
    case newMessage
    /// File › New Group or Room….
    case newRoom
    /// File › Create Space…: New Group or Room's sheet in space mode.
    case createSpace
    /// File › Browse Public Rooms….
    case joinRoom
    /// File › Open Link…: a sheet takes a pasted link to a message, a conversation or a person and opens it as a
    /// `matrix:` URI opened from another app opens.
    case openLink
    /// Edit › Find › Search: the toolbar's search field takes focus, searching the account.
    case search
    /// Edit › Find › Find in Conversation, and the header's Find: the toolbar's search field takes focus, scoped to the
    /// shown conversation (3.6.1).
    case findInConversation
    /// The search pane over every room, the results of the toolbar's search field.
    case searchAllRooms
    /// View › Home, and the rail's Home tab: the list shows every conversation of the scope.
    case home
    /// View › Direct Messages, and the rail's DMs tab: the list shows the direct messages.
    case directMessages
    /// View › Mentions, the rail's Mentions tab and the Dock menu's Mentions: the list pane shows the account's mentions.
    case mentions
    /// Open the account's Activity inbox.
    case activityInbox
    /// View › All Unreads: the list pane shows every conversation's unread messages, grouped by conversation.
    case allUnreads
    /// View › Show Sidebar.
    case toggleSidebar
    /// View › Show Details, and a click on the title chip.
    case toggleInspector
    /// View › Threads, and the header's Threads tab: the shown conversation's threads in place of its messages.
    case threads
    /// The member list in the inspector.
    case members
    /// View › Bigger.
    case bigger
    /// View › Smaller.
    case smaller
    /// View › Actual Size.
    case actualSize
    /// Conversation › Back.
    case back
    /// Conversation › Forward.
    case forward
    /// Conversation › Previous Conversation.
    case previousRoom
    /// Conversation › Next Conversation.
    case nextRoom
    /// Conversation › Previous Unread.
    case previousUnread
    /// Conversation › Next Unread.
    case nextUnread
    /// Conversation › Jump to Latest.
    case jumpToLatest
    /// Conversation › Jump to First Unread.
    case jumpToFirstUnread
    /// Conversation › Jump to Date…: a day is chosen, and the transcript opens at its first message (DC 9.9).
    case jumpToDate
    /// View › one of the Filter menu's first five spaces.
    case space(SpaceSlot)
    /// Conversation › Reply….
    case reply
    /// Conversation › Reply in Thread….
    case replyInThread
    /// Conversation › Tapback….
    case react
    /// Conversation › Mark as Read.
    case markAsRead
    /// The room's settings in the inspector.
    case roomInfo
    /// Conversation › Pin, or Unpin.
    case togglePin
    /// Conversation › Move to Low Priority, or Remove from Low Priority.
    case toggleLowPriority
    /// Conversation › Hide Alerts, or Show Alerts.
    case toggleAlerts
    /// Conversation › Start Voice Call, and the Call menu's Voice Call.
    case startVoiceCall
    /// Conversation › Start Video Call, and the Call menu's Video Call.
    case startVideoCall
    /// Conversation › Share My Screen…, and the Call menu's Share My Screen….
    case shareMyScreen
    /// Conversation › Leave Conversation….
    case leaveRoom
    /// Window › Fabric.
    case showMainWindow
    /// Window › Call Window.
    case showCallWindow
    /// Window › Answer Call.
    case answerCall
    /// Window › Decline Call.
    case declineCall
    /// Help › Fabric Help.
    case help
    /// Help › Export Logs….
    case exportLogs
    /// Help › Report a Problem….
    case reportProblem
    /// View › Unread: the list's Unread switch, a checkmark item (DESIGN.md 3.5.9).
    case unread
    /// View › Show Joins and Leaves: the shown conversation's switch from its details (3.8.2), a checkmark item.
    case joinsAndLeaves
    /// Conversation › Edit Last Message: edit in place on the account's last own message that can be edited (D16).
    case editLastMessage
    /// Conversation › Copy Link to Conversation (3.29.3).
    case copyConversationLink
    /// Conversation › Go to Pinned 1 to 9: the favourite at that place in the Favourites section (3.29.3).
    case goToFavourite(PinnedShortcut)
    /// Conversation › First Unpinned: the first conversation the list shows after the favourites (3.4.10).
    case firstAfterFavourites
    /// Conversation › Verify Ava Chen…: the one-to-one conversation's person (3.29.3, [S14]).
    case verifyPerson
    /// Conversation › Forget Conversation…, over a held conversation (3.29.3).
    case forgetConversation
}

/// A joined top-level space, by its position in the rail.
nonisolated package enum SpaceSlot: Int, Sendable, Hashable, CaseIterable {
    /// The first space.
    case one = 1
    /// The second space.
    case two
    /// The third space.
    case three
    /// The fourth space.
    case four
    /// The fifth space.
    case five
    /// The sixth space.
    case six
    /// The seventh space.
    case seven
    /// The eighth space.
    case eight
    /// The ninth space.
    case nine
}

/// Who carries out the shell's commands: the window's controller, installed by the composition root.
@MainActor package protocol MenuCommandHandling: AnyObject {
    /// Whether `command` applies now (a room is open, a message is selected, a call exists).
    func canPerform(_ command: MenuCommand) -> Bool
    /// Carries out `command`.
    func perform(_ command: MenuCommand)
    /// Whether the item of `command` shows a checkmark (View › Unread while the Unread filter is on).
    func isChecked(_ command: MenuCommand) -> Bool
}

extension MenuCommandHandling {
    /// No command is checked unless the handler says so.
    package func isChecked(_ command: MenuCommand) -> Bool {
        false
    }
}

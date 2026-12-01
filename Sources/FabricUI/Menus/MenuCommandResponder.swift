package import AppKit

/// The shell's own responder of the menu bar (DESIGN.md 3.29): it answers the `FabricMenuActions` actions W14.3 carries
/// out (the window, navigation, the conversation's gated items and the call items) by handing each to the window's
/// `MenuCommandHandling` as a `MenuCommand`, and validates each item by `canPerform(_:)`.
///
/// It registers itself with the window's `FabricMenuRouter` for exactly the actions of `MenuCommandResponder.answered`;
/// every other action waits for its surface package's responder and stays disabled until then.
///
/// ```swift
/// let shell = MenuCommandResponder(handler: windowController)
/// router.register(shell, for: MenuCommandResponder.answered)
/// ```
package final class MenuCommandResponder: NSObject, FabricMenuActions, NSMenuItemValidation {
    /// Who carries the commands out.
    package weak var handler: (any MenuCommandHandling)?
    /// A responder sending commands to `handler`.
    package init(handler: any MenuCommandHandling) {
        self.handler = handler
        super.init()
    }

    /// The actions the shell answers until a surface package registers its own, Share My Screen… among them: it places
    /// a call through `AccountCalls`' screen-share entry point (the A105 repair).
    package static let answered: Set<FabricMenuAction> = [
        .openSettings, .newMessage, .newGroupOrRoom, .createSpace, .browsePublicRooms, .openLink, .searchConversations, .findInConversation, .toggleListPane,
        .toggleDetails, .showSpace, .showMessagesScope, .showPeople,
        .makeTextBigger, .makeTextSmaller, .makeTextActualSize, .reply, .replyInThread, .tapback, .toggleRead, .toggleAlerts, .togglePin,
        .toggleLowPriority, .startVideoCall, .startVoiceCall, .shareMyScreen, .nextConversation, .previousConversation,
        .nextUnreadConversation, .previousUnreadConversation, .jumpToLatest, .jumpToFirstUnread, .goBack, .goForward, .leaveConversation,
        .showMainWindow, .showCallWindow, .answerCall, .declineCall, .showFabricHelp, .showKeyboardShortcuts, .exportLogs, .reportProblem, .showUnread, .toggleJoinsAndLeaves, .editLastMessage,
        .copyConversationLink, .goToPinned, .goToFirstUnpinned, .verifyPerson, .forgetConversation, .jumpToDate,
        .showThreads, .showActivity, .showMentions, .showAllUnreads,
    ]

    /// The shell's command for `action` sent by `sender` (a View menu space reads its place from the item's tag).
    package static func command(for action: FabricMenuAction, sender: Any?) -> MenuCommand? {
        switch action {
        case .openSettings: return .settings
        case .newMessage: return .newMessage
        case .newGroupOrRoom: return .newRoom
        case .createSpace: return .createSpace
        case .browsePublicRooms: return .joinRoom
        case .openLink: return .openLink
        case .searchConversations: return .search
        case .findInConversation: return .findInConversation
        case .showMessagesScope: return .home
        case .showPeople: return .directMessages
        case .toggleListPane: return .toggleSidebar
        case .toggleDetails: return .toggleInspector
        case .showSpace:
            guard let tag = (sender as? NSMenuItem)?.tag, let slot = SpaceSlot(rawValue: tag) else {
                return nil
            }
            return .space(slot)
        case .makeTextBigger: return .bigger
        case .makeTextSmaller: return .smaller
        case .makeTextActualSize: return .actualSize
        case .reply: return .reply
        case .replyInThread: return .replyInThread
        case .tapback: return .react
        case .toggleRead: return .markAsRead
        case .toggleAlerts: return .toggleAlerts
        case .togglePin: return .togglePin
        case .toggleLowPriority: return .toggleLowPriority
        case .startVideoCall: return .startVideoCall
        case .startVoiceCall: return .startVoiceCall
        case .shareMyScreen: return .shareMyScreen
        case .nextConversation: return .nextRoom
        case .previousConversation: return .previousRoom
        case .nextUnreadConversation: return .nextUnread
        case .previousUnreadConversation: return .previousUnread
        case .jumpToLatest: return .jumpToLatest
        case .jumpToFirstUnread: return .jumpToFirstUnread
        case .goBack: return .back
        case .goForward: return .forward
        case .leaveConversation: return .leaveRoom
        case .showMainWindow: return .showMainWindow
        case .showCallWindow: return .showCallWindow
        case .answerCall: return .answerCall
        case .declineCall: return .declineCall
        case .showFabricHelp, .showKeyboardShortcuts: return .help
        case .exportLogs: return .exportLogs
        case .reportProblem: return .reportProblem
        case .showUnread: return .unread
        case .toggleJoinsAndLeaves: return .joinsAndLeaves
        case .editLastMessage: return .editLastMessage
        case .copyConversationLink: return .copyConversationLink
        case .goToPinned:
            guard let tag = (sender as? NSMenuItem)?.tag, let place = PinnedShortcut(rawValue: tag) else {
                return nil
            }
            return .goToFavourite(place)
        case .goToFirstUnpinned: return .firstAfterFavourites
        case .verifyPerson: return .verifyPerson
        case .forgetConversation: return .forgetConversation
        case .jumpToDate: return .jumpToDate
        case .showThreads: return .threads
        case .showMentions: return .mentions
        case .showActivity: return .activityInbox
        case .showAllUnreads: return .allUnreads
        case .pasteAsFormattedMarkdown,
            .toggleShowTimes, .toggleUserTag, .newTag, .removeFromList, .toggleComposerBold, .toggleComposerItalic, .toggleComposerUnderline,
            .toggleComposerStrikethrough,
            .insertComposerLink, .toggleComposerInlineCode, .toggleComposerQuote, .toggleComposerBulletedList, .toggleComposerNumberedList,
            .toggleComposerCodeBlock, .contactServerSupport:
            return nil
        }
    }

    /// Enables an item when its command applies now, and checks it when its command says so.
    package func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let selector = menuItem.action, let action = FabricMenuAction(selector: selector), let handler,
            let command = Self.command(for: action, sender: menuItem)
        else {
            return false
        }
        menuItem.state = handler.isChecked(command) ? .on : .off
        return handler.canPerform(command)
    }

    /// Carries out `action`'s command for `sender`.
    private func run(_ action: FabricMenuAction, _ sender: Any?) {
        guard let command = Self.command(for: action, sender: sender) else {
            return
        }
        handler?.perform(command)
    }

    /// Fabric › Settings….
    @objc package func openSettings(_ sender: Any?) { run(.openSettings, sender) }
    /// File › New Message.
    @objc package func newMessage(_ sender: Any?) { run(.newMessage, sender) }
    /// File › New Group or Room….
    @objc package func newGroupOrRoom(_ sender: Any?) { run(.newGroupOrRoom, sender) }
    /// File › Create Space….
    @objc package func createSpace(_ sender: Any?) { run(.createSpace, sender) }
    /// File › Browse Public Rooms….
    @objc package func browsePublicRooms(_ sender: Any?) { run(.browsePublicRooms, sender) }
    /// File › Open Link….
    @objc package func openLink(_ sender: Any?) { run(.openLink, sender) }
    /// Edit › Find › Search.
    @objc package func searchConversations(_ sender: Any?) { run(.searchConversations, sender) }
    /// Edit › Find › Find in Conversation.
    @objc package func findInConversation(_ sender: Any?) { run(.findInConversation, sender) }
    /// View › Home.
    @objc package func showMessagesScope(_ sender: Any?) { run(.showMessagesScope, sender) }
    /// View › Direct Messages.
    @objc package func showPeople(_ sender: Any?) { run(.showPeople, sender) }
    /// View › Show Sidebar.
    @objc package func toggleListPane(_ sender: Any?) { run(.toggleListPane, sender) }
    /// View › Show Details.
    @objc package func toggleDetails(_ sender: Any?) { run(.toggleDetails, sender) }
    /// View › a space.
    @objc package func showSpace(_ sender: Any?) { run(.showSpace, sender) }
    /// View › Bigger.
    @objc package func makeTextBigger(_ sender: Any?) { run(.makeTextBigger, sender) }
    /// View › Smaller.
    @objc package func makeTextSmaller(_ sender: Any?) { run(.makeTextSmaller, sender) }
    /// View › Actual Size.
    @objc package func makeTextActualSize(_ sender: Any?) { run(.makeTextActualSize, sender) }
    /// Conversation › Reply….
    @objc package func reply(_ sender: Any?) { run(.reply, sender) }
    /// Conversation › Reply in Thread….
    @objc package func replyInThread(_ sender: Any?) { run(.replyInThread, sender) }
    /// Conversation › Tapback….
    @objc package func tapback(_ sender: Any?) { run(.tapback, sender) }
    /// Conversation › Mark as Read.
    @objc package func toggleRead(_ sender: Any?) { run(.toggleRead, sender) }
    /// Conversation › Hide Alerts.
    @objc package func toggleAlerts(_ sender: Any?) { run(.toggleAlerts, sender) }
    /// Conversation › Pin.
    @objc package func togglePin(_ sender: Any?) { run(.togglePin, sender) }
    /// Conversation › Move to Low Priority.
    @objc package func toggleLowPriority(_ sender: Any?) { run(.toggleLowPriority, sender) }
    /// Conversation › Start Video Call.
    @objc package func startVideoCall(_ sender: Any?) { run(.startVideoCall, sender) }
    /// Conversation › Start Voice Call.
    @objc package func startVoiceCall(_ sender: Any?) { run(.startVoiceCall, sender) }
    /// Conversation › Share My Screen….
    @objc package func shareMyScreen(_ sender: Any?) { run(.shareMyScreen, sender) }
    /// Conversation › Next Conversation.
    @objc package func nextConversation(_ sender: Any?) { run(.nextConversation, sender) }
    /// Conversation › Previous Conversation.
    @objc package func previousConversation(_ sender: Any?) { run(.previousConversation, sender) }
    /// Conversation › Next Unread.
    @objc package func nextUnreadConversation(_ sender: Any?) { run(.nextUnreadConversation, sender) }
    /// Conversation › Previous Unread.
    @objc package func previousUnreadConversation(_ sender: Any?) { run(.previousUnreadConversation, sender) }
    /// Conversation › Jump to Latest.
    @objc package func jumpToLatest(_ sender: Any?) { run(.jumpToLatest, sender) }
    /// Conversation › Jump to First Unread.
    @objc package func jumpToFirstUnread(_ sender: Any?) { run(.jumpToFirstUnread, sender) }
    /// Conversation › Back.
    @objc package func goBack(_ sender: Any?) { run(.goBack, sender) }
    /// Conversation › Forward.
    @objc package func goForward(_ sender: Any?) { run(.goForward, sender) }
    /// Conversation › Leave Conversation….
    @objc package func leaveConversation(_ sender: Any?) { run(.leaveConversation, sender) }
    /// Window › Fabric.
    @objc package func showMainWindow(_ sender: Any?) { run(.showMainWindow, sender) }
    /// Window › Call Window.
    @objc package func showCallWindow(_ sender: Any?) { run(.showCallWindow, sender) }
    /// Window › Answer Call.
    @objc package func answerCall(_ sender: Any?) { run(.answerCall, sender) }
    /// Window › Decline Call.
    @objc package func declineCall(_ sender: Any?) { run(.declineCall, sender) }
    /// Help › Fabric Help.
    @objc package func showFabricHelp(_ sender: Any?) { run(.showFabricHelp, sender) }
    /// Opens the existing shortcut reference.
    @objc package func showKeyboardShortcuts(_ sender: Any?) { run(.showKeyboardShortcuts, sender) }
    /// Help › Export Logs….
    @objc package func exportLogs(_ sender: Any?) { run(.exportLogs, sender) }
    /// Help › Report a Problem….
    @objc package func reportProblem(_ sender: Any?) { run(.reportProblem, sender) }
    /// View › Unread.
    @objc package func showUnread(_ sender: Any?) { run(.showUnread, sender) }
    /// View › Threads.
    @objc package func showThreads(_ sender: Any?) { run(.showThreads, sender) }
    /// View › Mentions, the rail's Mentions tab and the Dock menu's Mentions.
    @objc package func showActivity(_ sender: Any?) { run(.showActivity, sender) }

    @objc package func showMentions(_ sender: Any?) { run(.showMentions, sender) }
    /// View › All Unreads.
    @objc package func showAllUnreads(_ sender: Any?) { run(.showAllUnreads, sender) }
    /// View › Show Joins and Leaves.
    @objc package func toggleJoinsAndLeaves(_ sender: Any?) { run(.toggleJoinsAndLeaves, sender) }
    /// Conversation › Edit Last Message.
    @objc package func editLastMessage(_ sender: Any?) { run(.editLastMessage, sender) }
    /// Conversation › Copy Link to Conversation.
    @objc package func copyConversationLink(_ sender: Any?) { run(.copyConversationLink, sender) }
    /// Conversation › Go to Pinned 1 to 9.
    @objc package func goToPinned(_ sender: Any?) { run(.goToPinned, sender) }
    /// Conversation › First Unpinned.
    @objc package func goToFirstUnpinned(_ sender: Any?) { run(.goToFirstUnpinned, sender) }
    /// Conversation › Verify….
    @objc package func verifyPerson(_ sender: Any?) { run(.verifyPerson, sender) }
    /// Conversation › Forget Conversation….
    @objc package func forgetConversation(_ sender: Any?) { run(.forgetConversation, sender) }
    /// Conversation › Jump to Date….
    @objc package func jumpToDate(_ sender: Any?) { run(.jumpToDate, sender) }
}

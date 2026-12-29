package import AppKit

/// The window delegate is the AppKit target for window commands. Text editing stays with the
/// first responder. Menu validation and dispatch share the mapping from selector and item tag.
package final class FabricMenuRouter: NSResponder, NSMenuItemValidation, NSWindowDelegate {
    package weak var handler: (any MenuCommandHandling)?
    /// What the window does as it closes: the shown account's composers let go of their rooms, so typing stops
    /// (ES 1.8.6 rule 11).
    package var closing: @MainActor () -> Void = {}

    override package init() {
        super.init()
    }

    /// Routers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// What the window does when it is minimised, brought back or covered: the ring mirrors follow it (DESIGN.md 3.25.3).
    package var moved: @MainActor () -> Void = {}
    /// Updates the shell when the window finishes entering or leaving full screen.
    package var fullScreenChanged: @MainActor (Bool) -> Void = { _ in }
    /// Whether a sheet or alert is up on the window, which disables every item but the app-wide ones and the sheet's own
    /// (3.29.2).
    package var windowUnderSheet: @MainActor () -> Bool = { false }
    /// The window's items the sheet up on it stands for, which keep their responders' answer under it: the details
    /// sheet's View › Hide Details ⌥⌘I closes the sheet (3.13: "⌥⌘I toggles it"); none under any other sheet or alert.
    package var sheetOwnActions: @MainActor () -> Set<FabricMenuAction> = { [] }

    /// The window is closing.
    package func windowWillClose(_ notification: Notification) {
        closing()
    }

    /// File › Close Viewer while the media viewer shows (DESIGN.md C71): the viewer closes, the window stays.
    package func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let viewer = MediaViewer.showing(in: sender) else {
            return true
        }
        viewer.close()
        return false
    }

    /// The window was minimised.
    package func windowDidMiniaturize(_ notification: Notification) {
        moved()
    }

    /// The window was brought back from the Dock.
    package func windowDidDeminiaturize(_ notification: Notification) {
        moved()
    }

    /// The window was covered or uncovered, another Space included.
    package func windowDidChangeOcclusionState(_ notification: Notification) {
        moved()
    }

    package func windowDidEnterFullScreen(_ notification: Notification) {
        fullScreenChanged(true)
    }

    package func windowDidExitFullScreen(_ notification: Notification) {
        fullScreenChanged(false)
    }

    /// A sheet gets the first chance to handle its keys. AppKit can still ask the main window
    /// about an item, so only app-wide actions and the sheet's own actions remain enabled.
    package func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let selector = item.action, let action = FabricMenuAction(selector: selector), action.routing == .window else {
            return true
        }
        guard let handler, let command = Self.command(for: action, sender: item) else { return false }
        if windowUnderSheet(), !FabricMenuAction.appWide.contains(action), !sheetOwnActions().contains(action) {
            return false
        }
        item.state = handler.isChecked(command) ? .on : .off
        return handler.canPerform(command)
    }

    package func perform(_ action: FabricMenuAction, sender: Any?) {
        guard let handler, let command = Self.command(for: action, sender: sender) else { return }
        handler.perform(command)
    }

    private static func command(for action: FabricMenuAction, sender: Any?) -> MenuCommand? {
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
        case .toggleRead:
            if let command = (sender as? NSMenuItem)?.representedObject as? MenuCommand, case .setRead = command {
                return command
            }
            return .markAsRead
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
            .removeFromList, .toggleComposerBold, .toggleComposerItalic, .toggleComposerUnderline,
            .toggleComposerStrikethrough,
            .insertComposerLink, .toggleComposerInlineCode, .toggleComposerQuote, .toggleComposerBulletedList, .toggleComposerNumberedList,
            .toggleComposerCodeBlock, .contactServerSupport:
            return nil
        }
    }

    // MARK: AppKit entry points

    @objc package func openSettings(_ sender: Any?) { perform(.openSettings, sender: sender) }
    @objc package func newMessage(_ sender: Any?) { perform(.newMessage, sender: sender) }
    @objc package func newGroupOrRoom(_ sender: Any?) { perform(.newGroupOrRoom, sender: sender) }
    @objc package func createSpace(_ sender: Any?) { perform(.createSpace, sender: sender) }
    @objc package func browsePublicRooms(_ sender: Any?) { perform(.browsePublicRooms, sender: sender) }
    @objc package func openLink(_ sender: Any?) { perform(.openLink, sender: sender) }
    @objc package func searchConversations(_ sender: Any?) { perform(.searchConversations, sender: sender) }
    @objc package func findInConversation(_ sender: Any?) { perform(.findInConversation, sender: sender) }
    @objc package func showMessagesScope(_ sender: Any?) { perform(.showMessagesScope, sender: sender) }
    @objc package func showPeople(_ sender: Any?) { perform(.showPeople, sender: sender) }
    @objc package func toggleListPane(_ sender: Any?) { perform(.toggleListPane, sender: sender) }
    @objc package func toggleDetails(_ sender: Any?) { perform(.toggleDetails, sender: sender) }
    @objc package func showSpace(_ sender: Any?) { perform(.showSpace, sender: sender) }
    @objc package func makeTextBigger(_ sender: Any?) { perform(.makeTextBigger, sender: sender) }
    @objc package func makeTextSmaller(_ sender: Any?) { perform(.makeTextSmaller, sender: sender) }
    @objc package func makeTextActualSize(_ sender: Any?) { perform(.makeTextActualSize, sender: sender) }
    @objc package func reply(_ sender: Any?) { perform(.reply, sender: sender) }
    @objc package func replyInThread(_ sender: Any?) { perform(.replyInThread, sender: sender) }
    @objc package func tapback(_ sender: Any?) { perform(.tapback, sender: sender) }
    @objc package func toggleRead(_ sender: Any?) { perform(.toggleRead, sender: sender) }
    @objc package func toggleAlerts(_ sender: Any?) { perform(.toggleAlerts, sender: sender) }
    @objc package func togglePin(_ sender: Any?) { perform(.togglePin, sender: sender) }
    @objc package func toggleLowPriority(_ sender: Any?) { perform(.toggleLowPriority, sender: sender) }
    @objc package func startVideoCall(_ sender: Any?) { perform(.startVideoCall, sender: sender) }
    @objc package func startVoiceCall(_ sender: Any?) { perform(.startVoiceCall, sender: sender) }
    @objc package func shareMyScreen(_ sender: Any?) { perform(.shareMyScreen, sender: sender) }
    @objc package func nextConversation(_ sender: Any?) { perform(.nextConversation, sender: sender) }
    @objc package func previousConversation(_ sender: Any?) { perform(.previousConversation, sender: sender) }
    @objc package func nextUnreadConversation(_ sender: Any?) { perform(.nextUnreadConversation, sender: sender) }
    @objc package func previousUnreadConversation(_ sender: Any?) { perform(.previousUnreadConversation, sender: sender) }
    @objc package func jumpToLatest(_ sender: Any?) { perform(.jumpToLatest, sender: sender) }
    @objc package func jumpToFirstUnread(_ sender: Any?) { perform(.jumpToFirstUnread, sender: sender) }
    @objc package func goBack(_ sender: Any?) { perform(.goBack, sender: sender) }
    @objc package func goForward(_ sender: Any?) { perform(.goForward, sender: sender) }
    @objc package func leaveConversation(_ sender: Any?) { perform(.leaveConversation, sender: sender) }
    @objc package func showMainWindow(_ sender: Any?) { perform(.showMainWindow, sender: sender) }
    @objc package func showCallWindow(_ sender: Any?) { perform(.showCallWindow, sender: sender) }
    @objc package func answerCall(_ sender: Any?) { perform(.answerCall, sender: sender) }
    @objc package func declineCall(_ sender: Any?) { perform(.declineCall, sender: sender) }
    @objc package func showFabricHelp(_ sender: Any?) { perform(.showFabricHelp, sender: sender) }
    @objc package func showKeyboardShortcuts(_ sender: Any?) { perform(.showKeyboardShortcuts, sender: sender) }
    @objc package func exportLogs(_ sender: Any?) { perform(.exportLogs, sender: sender) }
    @objc package func reportProblem(_ sender: Any?) { perform(.reportProblem, sender: sender) }
    @objc package func showUnread(_ sender: Any?) { perform(.showUnread, sender: sender) }
    @objc package func showThreads(_ sender: Any?) { perform(.showThreads, sender: sender) }
    @objc package func showActivity(_ sender: Any?) { perform(.showActivity, sender: sender) }
    @objc package func showMentions(_ sender: Any?) { perform(.showMentions, sender: sender) }
    @objc package func showAllUnreads(_ sender: Any?) { perform(.showAllUnreads, sender: sender) }
    @objc package func toggleJoinsAndLeaves(_ sender: Any?) { perform(.toggleJoinsAndLeaves, sender: sender) }
    @objc package func editLastMessage(_ sender: Any?) { perform(.editLastMessage, sender: sender) }
    @objc package func copyConversationLink(_ sender: Any?) { perform(.copyConversationLink, sender: sender) }
    @objc package func goToPinned(_ sender: Any?) { perform(.goToPinned, sender: sender) }
    @objc package func goToFirstUnpinned(_ sender: Any?) { perform(.goToFirstUnpinned, sender: sender) }
    @objc package func verifyPerson(_ sender: Any?) { perform(.verifyPerson, sender: sender) }
    @objc package func forgetConversation(_ sender: Any?) { perform(.forgetConversation, sender: sender) }
    @objc package func jumpToDate(_ sender: Any?) { perform(.jumpToDate, sender: sender) }
}

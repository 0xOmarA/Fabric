package import AppKit
internal import FabricCore
internal import os

/// The main window's menu responder (DESIGN.md 3.29, ES 1.8.8): it sits where AppKit looks for actions after the
/// focused view and the window (it is the window's delegate), and hands each `FabricMenuActions` action to the responder
/// registered for it, so an item works whatever has focus, and every surface package adds its responders without
/// editing the shell.
///
/// An action no responder has registered for is not answered here: AppKit finds no target, so the item is visible and
/// disabled (and `validateMenuItem(_:)` says false if asked directly). While a sheet or alert is up on the window
/// (`windowUnderSheet`), every item that acts on the window is disabled, whoever answers it, and only the Fabric, Window
/// and Help menus' items (`FabricMenuAction.appWide`) and the items the sheet itself stands for (`sheetOwnActions`: the
/// details sheet's View › Hide Details ⌥⌘I, which closes it, 3.13) keep their responders' answer (3.29.2's "Under a
/// sheet"): the sheet is the key window, but AppKit still searches the main window's responder chain and its delegate
/// after the sheet's, so nothing else would disable them. A later registration for an action replaces an
/// earlier one until it is withdrawn, so a surface package can take over an action the shell answered before it was
/// built. A registered responder that adopts `NSMenuItemValidation` decides its items' enabled state; one that adopts
/// `FabricMenuVisibility` decides whether its gated items are drawn.
///
/// ```swift
/// let router = FabricMenuRouter()
/// window.delegate = router
/// let token = router.register(transcript, for: [.reply, .replyInThread, .tapback, .editLastMessage])
/// router.withdraw(token)
/// ```
package final class FabricMenuRouter: NSResponder, NSMenuItemValidation, NSWindowDelegate, FabricMenuActions {
    /// The registrations, newest last.
    private var registrations: [MenuRegistration] = []
    /// The next registration's number.
    private var nextToken = 0
    /// Counts for checks.
    package private(set) var statistics = FabricMenuRouterStatistics()
    /// What the window does as it closes: the shown account's composers let go of their rooms, so typing stops
    /// (ES 1.8.6 rule 11).
    package var closing: @MainActor () -> Void = {}

    /// A router with nothing registered.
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

    /// Registers `responder` for `actions`; actions the responder does not implement are left out (and logged), so the
    /// router never forwards a message nobody answers.
    @discardableResult
    package func register(_ responder: any FabricMenuActions, for actions: Set<FabricMenuAction>) -> FabricMenuRegistration {
        var answered: Set<FabricMenuAction> = []
        for action in actions {
            guard action.routing == .registered else {
                Log.ui.error("a responder registered for a menu action the responder chain carries: \(action.rawValue, privacy: .public)")
                continue
            }
            guard responder.responds(to: action.selector) else {
                Log.ui.error("a responder registered for a menu action it does not implement: \(action.rawValue, privacy: .public)")
                continue
            }
            answered.insert(action)
        }
        nextToken += 1
        let token = FabricMenuRegistration(number: nextToken)
        registrations.append(MenuRegistration(token: token, responder: responder, actions: answered))
        statistics.registrations += 1
        return token
    }

    /// Withdraws a registration; the action goes back to the responder registered before it, or to none.
    package func withdraw(_ registration: FabricMenuRegistration) {
        registrations.removeAll { $0.token == registration }
    }

    /// The responder that carries `action` now, if any.
    package func responder(for action: FabricMenuAction) -> (any FabricMenuActions)? {
        registrations.last { entry in entry.actions.contains(action) && entry.responder != nil }?.responder
    }

    /// Whether some responder carries `action`.
    package func isRegistered(_ action: FabricMenuAction) -> Bool {
        responder(for: action) != nil
    }

    /// Whether `action`'s item is drawn: the registered responder's answer when it adopts `FabricMenuVisibility`,
    /// otherwise shown (a stub is shown and disabled).
    package func presence(of action: FabricMenuAction) -> FabricMenuPresence {
        guard let visibility = responder(for: action) as? any FabricMenuVisibility else {
            return .shown
        }
        return visibility.menuPresence(of: action)
    }

    /// Performs `action` for `sender` through its registered responder, as AppKit would; returns whether a responder took
    /// it (the shell's own commands and the checks use it).
    @discardableResult
    package func perform(_ action: FabricMenuAction, sender: Any?) -> FabricMenuDelivery {
        guard let responder = responder(for: action) else {
            return .noResponder
        }
        statistics.forwarded += 1
        NSApplication.shared.sendAction(action.selector, to: responder, from: sender)
        return .delivered
    }

    /// Answers a registered action's selector only while a responder carries it, so AppKit finds no target, and
    /// disables the item, for an action nobody has registered.
    nonisolated override package func responds(to aSelector: Selector!) -> Bool {
        guard let aSelector, let action = FabricMenuAction(selector: aSelector), action.routing == .registered else {
            return super.responds(to: aSelector)
        }
        guard Thread.isMainThread else {
            return false
        }
        return MainActor.assumeIsolated { isRegistered(action) }
    }

    /// Hands `action` sent by `sender` to its registered responder.
    private func deliver(_ action: FabricMenuAction, _ sender: Any?) {
        perform(action, sender: sender)
    }

    /// The enabled state of a Fabric item: false with no registered responder, and false under a sheet on the window
    /// unless the item is app-wide or the sheet's own; otherwise the responder's own validation, or true when it has
    /// none. Items of other actions are enabled (AppKit asks only for the router's own targets).
    package func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let selector = menuItem.action, let action = FabricMenuAction(selector: selector), action.routing == .registered else {
            return true
        }
        guard let responder = responder(for: action), isAnsweredUnderSheet(action) || !windowUnderSheet() else {
            return false
        }
        guard let validation = responder as? any NSMenuItemValidation else {
            return true
        }
        return validation.validateMenuItem(menuItem)
    }

    /// Whether `action`'s item keeps its responder's answer while a sheet is up on the window: an app-wide item, or one
    /// the sheet stands for.
    private func isAnsweredUnderSheet(_ action: FabricMenuAction) -> Bool {
        FabricMenuAction.appWide.contains(action) || sheetOwnActions().contains(action)
    }

    // MARK: The actions, each handed to its registered responder

    /// Fabric › Settings… ⌘,. Hands it to its registered responder.
    @objc package func openSettings(_ sender: Any?) { deliver(.openSettings, sender) }
    /// File › New Message ⌘N. Hands it to its registered responder.
    @objc package func newMessage(_ sender: Any?) { deliver(.newMessage, sender) }
    /// File › New Group or Room… ⇧⌘N. Hands it to its registered responder.
    @objc package func newGroupOrRoom(_ sender: Any?) { deliver(.newGroupOrRoom, sender) }
    /// File › Create Space…. Hands it to its registered responder.
    @objc package func createSpace(_ sender: Any?) { deliver(.createSpace, sender) }
    /// File › Browse Public Rooms… ⌘J. Hands it to its registered responder.
    @objc package func browsePublicRooms(_ sender: Any?) { deliver(.browsePublicRooms, sender) }
    /// File › Open Link… ⌘O. Hands it to its registered responder.
    @objc package func openLink(_ sender: Any?) { deliver(.openLink, sender) }
    /// Edit › Find › Search ⌘F: focuses the sidebar's search field. Hands it to its registered responder.
    @objc package func searchConversations(_ sender: Any?) { deliver(.searchConversations, sender) }
    /// Edit › Find › Find in Conversation ⌥⌘F: the search field scoped to the shown conversation. Hands it to its registered responder.
    @objc package func findInConversation(_ sender: Any?) { deliver(.findInConversation, sender) }
    /// View › Show Sidebar ⌃⌘S. Hands it to its registered responder.
    @objc package func toggleListPane(_ sender: Any?) { deliver(.toggleListPane, sender) }
    /// View › Show Details ⌥⌘I (or Hide Details). Hands it to its registered responder.
    @objc package func toggleDetails(_ sender: Any?) { deliver(.toggleDetails, sender) }
    /// View › Messages ⌃⌘1: the Filter menu's Messages scope. Hands it to its registered responder.
    @objc package func showMessagesScope(_ sender: Any?) { deliver(.showMessagesScope, sender) }
    /// View › the spaces ⌃⌘2 to ⌃⌘6, the item's tag naming the space's place (1 to 5). Hands it to its registered responder.
    @objc package func showSpace(_ sender: Any?) { deliver(.showSpace, sender) }
    /// View › Unread ⌃⌘7. Hands it to its registered responder.
    @objc package func showUnread(_ sender: Any?) { deliver(.showUnread, sender) }
    /// View › People ⌃⌘8. Hands it to its registered responder.
    @objc package func showPeople(_ sender: Any?) { deliver(.showPeople, sender) }
    /// View › Mentions ⌃⌘9. Hands it to its registered responder.
    @objc package func showActivity(_ sender: Any?) { deliver(.showActivity, sender) }

    @objc package func showMentions(_ sender: Any?) { deliver(.showMentions, sender) }
    /// View › All Unreads. Hands it to its registered responder.
    @objc package func showAllUnreads(_ sender: Any?) { deliver(.showAllUnreads, sender) }
    /// View › Threads.
    @objc package func showThreads(_ sender: Any?) { deliver(.showThreads, sender) }
    /// View › Show Times. Hands it to its registered responder.
    @objc package func toggleShowTimes(_ sender: Any?) { deliver(.toggleShowTimes, sender) }
    /// View › Show Joins and Leaves. Hands it to its registered responder.
    @objc package func toggleJoinsAndLeaves(_ sender: Any?) { deliver(.toggleJoinsAndLeaves, sender) }
    /// View › Bigger ⌘+. Hands it to its registered responder.
    @objc package func makeTextBigger(_ sender: Any?) { deliver(.makeTextBigger, sender) }
    /// View › Smaller ⌘−. Hands it to its registered responder.
    @objc package func makeTextSmaller(_ sender: Any?) { deliver(.makeTextSmaller, sender) }
    /// View › Actual Size. Hands it to its registered responder.
    @objc package func makeTextActualSize(_ sender: Any?) { deliver(.makeTextActualSize, sender) }
    /// Conversation › Reply… ⌘R. Hands it to its registered responder.
    @objc package func reply(_ sender: Any?) { deliver(.reply, sender) }
    /// Conversation › Reply in Thread… ⇧⌘R. Hands it to its registered responder.
    @objc package func replyInThread(_ sender: Any?) { deliver(.replyInThread, sender) }
    /// Conversation › Tapback… ⌘T. Hands it to its registered responder.
    @objc package func tapback(_ sender: Any?) { deliver(.tapback, sender) }
    /// Conversation › Edit Last Message ⌘E. Hands it to its registered responder.
    @objc package func editLastMessage(_ sender: Any?) { deliver(.editLastMessage, sender) }
    /// Conversation › Mark as Read, or Mark as Unread, ⇧⌘U. Hands it to its registered responder.
    @objc package func toggleRead(_ sender: Any?) { deliver(.toggleRead, sender) }
    /// Conversation › Hide Alerts, or Show Alerts, ⌥⌘M. Hands it to its registered responder.
    @objc package func toggleAlerts(_ sender: Any?) { deliver(.toggleAlerts, sender) }
    /// Conversation › Pin, or Unpin. Hands it to its registered responder.
    @objc package func togglePin(_ sender: Any?) { deliver(.togglePin, sender) }
    /// Conversation › Move to Low Priority, or Remove from Low Priority. Hands it to its registered responder.
    @objc package func toggleLowPriority(_ sender: Any?) { deliver(.toggleLowPriority, sender) }
    /// the tag). Hands it to its registered responder.
    @objc package func toggleUserTag(_ sender: Any?) { deliver(.toggleUserTag, sender) }
    /// Conversation › Tags › New Tag…. Hands it to its registered responder.
    @objc package func newTag(_ sender: Any?) { deliver(.newTag, sender) }
    /// Conversation › Copy Link to Conversation. Hands it to its registered responder.
    @objc package func copyConversationLink(_ sender: Any?) { deliver(.copyConversationLink, sender) }
    /// Conversation › Start Video Call, and the toolbar Call menu's Video Call. Hands it to its registered responder.
    @objc package func startVideoCall(_ sender: Any?) { deliver(.startVideoCall, sender) }
    /// Conversation › Start Voice Call, and the toolbar Call menu's Voice Call. Hands it to its registered responder.
    @objc package func startVoiceCall(_ sender: Any?) { deliver(.startVoiceCall, sender) }
    /// Conversation › Share My Screen…, and the toolbar Call menu's Share My Screen…. Hands it to its registered responder.
    @objc package func shareMyScreen(_ sender: Any?) { deliver(.shareMyScreen, sender) }
    /// Conversation › Next Conversation ⌃Tab. Hands it to its registered responder.
    @objc package func nextConversation(_ sender: Any?) { deliver(.nextConversation, sender) }
    /// Conversation › Previous Conversation ⌃⇧Tab. Hands it to its registered responder.
    @objc package func previousConversation(_ sender: Any?) { deliver(.previousConversation, sender) }
    /// Conversation › Next Unread ⌥⇧↓. Hands it to its registered responder.
    @objc package func nextUnreadConversation(_ sender: Any?) { deliver(.nextUnreadConversation, sender) }
    /// Conversation › Previous Unread ⌥⇧↑. Hands it to its registered responder.
    @objc package func previousUnreadConversation(_ sender: Any?) { deliver(.previousUnreadConversation, sender) }
    /// Conversation › Go to Favourite › Favourite 1 to 9 ⌘1 to ⌘9, the item's tag naming the pin's place. Hands it to its registered responder.
    @objc package func goToPinned(_ sender: Any?) { deliver(.goToPinned, sender) }
    /// Conversation › Go to Favourite › First Conversation After Favourites ⌥⌘1. Hands it to its registered responder.
    @objc package func goToFirstUnpinned(_ sender: Any?) { deliver(.goToFirstUnpinned, sender) }
    /// Conversation › Jump to Latest ⌘↓. Hands it to its registered responder.
    @objc package func jumpToLatest(_ sender: Any?) { deliver(.jumpToLatest, sender) }
    /// Conversation › Jump to First Unread ⇧PageUp. Hands it to its registered responder.
    @objc package func jumpToFirstUnread(_ sender: Any?) { deliver(.jumpToFirstUnread, sender) }
    /// Conversation › Jump to Date… ⇧⌘T. Hands it to its registered responder.
    @objc package func jumpToDate(_ sender: Any?) { deliver(.jumpToDate, sender) }
    /// Conversation › Back ⌘[. Hands it to its registered responder.
    @objc package func goBack(_ sender: Any?) { deliver(.goBack, sender) }
    /// Conversation › Forward ⌘]. Hands it to its registered responder.
    @objc package func goForward(_ sender: Any?) { deliver(.goForward, sender) }
    /// Conversation › Verify Alice…. Hands it to its registered responder.
    @objc package func verifyPerson(_ sender: Any?) { deliver(.verifyPerson, sender) }
    /// Conversation › Leave Conversation…. Hands it to its registered responder.
    @objc package func leaveConversation(_ sender: Any?) { deliver(.leaveConversation, sender) }
    /// Conversation › Forget Conversation… (over a held conversation). Hands it to its registered responder.
    @objc package func forgetConversation(_ sender: Any?) { deliver(.forgetConversation, sender) }
    /// Conversation › Remove from List… (over a held conversation, where Forget is not offered). Hands it to its registered responder.
    @objc package func removeFromList(_ sender: Any?) { deliver(.removeFromList, sender) }
    /// Window › Fabric ⌘0: brings the main window forward. Hands it to its registered responder.
    @objc package func showMainWindow(_ sender: Any?) { deliver(.showMainWindow, sender) }
    /// Window › Call Window. Hands it to its registered responder.
    @objc package func showCallWindow(_ sender: Any?) { deliver(.showCallWindow, sender) }
    /// Window › Answer Call.
    @objc package func answerCall(_ sender: Any?) { deliver(.answerCall, sender) }
    /// Window › Decline Call.
    @objc package func declineCall(_ sender: Any?) { deliver(.declineCall, sender) }
    /// Help › Fabric Help. Hands it to its registered responder.
    @objc package func showFabricHelp(_ sender: Any?) { deliver(.showFabricHelp, sender) }
    /// Routes the existing shortcut reference.
    @objc package func showKeyboardShortcuts(_ sender: Any?) { deliver(.showKeyboardShortcuts, sender) }
    /// Help › Export Logs…. Hands it to its registered responder.
    @objc package func exportLogs(_ sender: Any?) { deliver(.exportLogs, sender) }
    /// Help › Report a Problem…. Hands it to its registered responder.
    @objc package func reportProblem(_ sender: Any?) { deliver(.reportProblem, sender) }
    /// Help › Contact Server Support…. Hands it to its registered responder.
    @objc package func contactServerSupport(_ sender: Any?) { deliver(.contactServerSupport, sender) }
}

/// A registration's handle, for withdrawing it.
nonisolated package struct FabricMenuRegistration: Sendable, Hashable {
    /// Its number, unique in its router.
    let number: Int
}

/// Whether a performed action reached a responder.
nonisolated package enum FabricMenuDelivery: Sendable, Equatable {
    /// The registered responder carried it out.
    case delivered
    /// No responder is registered for it.
    case noResponder
}

/// Counts of the router, so checks read its behaviour with numbers.
nonisolated package struct FabricMenuRouterStatistics: Sendable, Equatable {
    /// Registrations made.
    package var registrations = 0
    /// Actions handed on to a responder.
    package var forwarded = 0
}

/// One registration: a responder, held weakly, and the actions it carries.
@MainActor
private struct MenuRegistration {
    /// The handle.
    let token: FabricMenuRegistration
    /// The responder.
    weak var responder: (any FabricMenuActions)?
    /// Its actions.
    let actions: Set<FabricMenuAction>

    /// A registration of `responder` for `actions`.
    init(token: FabricMenuRegistration, responder: any FabricMenuActions, actions: Set<FabricMenuAction>) {
        self.token = token
        self.responder = responder
        self.actions = actions
    }
}

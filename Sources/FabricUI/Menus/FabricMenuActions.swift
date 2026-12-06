package import AppKit

/// Every action of Fabric's menu bar that is not one of AppKit's standard actions (DESIGN.md 3.29, ES 1.8.8).
///
/// The shell builds the whole bar in one place, and each surface package implements its own items' actions in its own
/// responders, so the selectors live in one protocol that no package has to edit. Every method is optional: a responder
/// implements the ones it owns and registers itself for them with the window's `FabricMenuRouter`. An item whose action
/// no responder has registered for stays visible and disabled.
///
/// ```swift
/// final class TranscriptResponder: NSObject, FabricMenuActions {
///     @objc func reply(_ sender: Any?) { overlay.open(on: target) }
/// }
/// router.register(transcript, for: [.reply])
/// ```
@MainActor @objc package protocol FabricMenuActions: NSObjectProtocol {
    /// Fabric › Settings… ⌘,.
    @objc optional func openSettings(_ sender: Any?)
    /// File › New Message ⌘N.
    @objc optional func newMessage(_ sender: Any?)
    /// File › New Group or Room… ⇧⌘N.
    @objc optional func newGroupOrRoom(_ sender: Any?)
    /// File › Create Space….
    @objc optional func createSpace(_ sender: Any?)
    /// File › Browse Public Rooms… ⌘J.
    @objc optional func browsePublicRooms(_ sender: Any?)
    /// File › Open Link… ⌘O: a sheet that takes a pasted link to a message, a conversation or a person.
    @objc optional func openLink(_ sender: Any?)
    /// Edit › Paste as Formatted Markdown (the composer's text view, through the responder chain).
    @objc optional func pasteAsFormattedMarkdown(_ sender: Any?)
    /// Edit › Find › Search ⌘F: focuses the sidebar's search field.
    @objc optional func searchConversations(_ sender: Any?)
    /// Edit › Find › Find in Conversation ⌥⌘F: the search field scoped to the shown conversation.
    @objc optional func findInConversation(_ sender: Any?)
    /// View › Show Sidebar ⌃⌘S: the list pane collapses or comes back. Fabric's own action, as the list pane is not
    /// the system's sidebar item, so AppKit answers no `toggleSidebar(_:)` for it.
    @objc optional func toggleListPane(_ sender: Any?)
    /// View › Show Details ⌥⌘I (or Hide Details).
    @objc optional func toggleDetails(_ sender: Any?)
    /// View › Messages ⌃⌘1: the Filter menu's Messages scope.
    @objc optional func showMessagesScope(_ sender: Any?)
    /// View › the spaces ⌃⌘2 to ⌃⌘6, the item's tag naming the space's place (1 to 5).
    @objc optional func showSpace(_ sender: Any?)
    /// View › Unread ⌃⌘7.
    @objc optional func showUnread(_ sender: Any?)
    /// View › People ⌃⌘8.
    @objc optional func showPeople(_ sender: Any?)
    /// View › Mentions ⌃⌘9.
    @objc optional func showActivity(_ sender: Any?)
    @objc optional func showMentions(_ sender: Any?)
    /// View › All Unreads: every conversation's unread messages in the Home list's place.
    @objc optional func showAllUnreads(_ sender: Any?)
    /// View › Threads: the shown conversation's Threads tab (DESIGN.md 3.7.3).
    @objc optional func showThreads(_ sender: Any?)
    /// View › Show Times.
    @objc optional func toggleShowTimes(_ sender: Any?)
    /// View › Show Joins and Leaves.
    @objc optional func toggleJoinsAndLeaves(_ sender: Any?)
    /// View › Bigger ⌘+.
    @objc optional func makeTextBigger(_ sender: Any?)
    /// View › Smaller ⌘−.
    @objc optional func makeTextSmaller(_ sender: Any?)
    /// View › Actual Size.
    @objc optional func makeTextActualSize(_ sender: Any?)
    /// Conversation › Reply… ⌘R.
    @objc optional func reply(_ sender: Any?)
    /// Conversation › Reply in Thread… ⇧⌘R.
    @objc optional func replyInThread(_ sender: Any?)
    /// Conversation › Tapback… ⌘T.
    @objc optional func tapback(_ sender: Any?)
    /// Conversation › Edit Last Message ⌘E.
    @objc optional func editLastMessage(_ sender: Any?)
    /// Conversation › Mark as Read, or Mark as Unread, ⇧⌘U.
    @objc optional func toggleRead(_ sender: Any?)
    /// Conversation › Hide Alerts, or Show Alerts, ⌥⌘M.
    @objc optional func toggleAlerts(_ sender: Any?)
    /// Conversation › Pin, or Unpin.
    @objc optional func togglePin(_ sender: Any?)
    /// Conversation › Move to Low Priority, or Remove from Low Priority.
    @objc optional func toggleLowPriority(_ sender: Any?)
    /// Conversation › Tags › one of the account's tags (W14.4 fills the submenu; the item's represented object names
    /// the tag).
    @objc optional func toggleUserTag(_ sender: Any?)
    /// Conversation › Tags › New Tag….
    @objc optional func newTag(_ sender: Any?)
    /// Conversation › Copy Link to Conversation.
    @objc optional func copyConversationLink(_ sender: Any?)
    /// Conversation › Start Video Call, and the toolbar Call menu's Video Call.
    @objc optional func startVideoCall(_ sender: Any?)
    /// Conversation › Start Voice Call, and the toolbar Call menu's Voice Call.
    @objc optional func startVoiceCall(_ sender: Any?)
    /// Conversation › Share My Screen…, and the toolbar Call menu's Share My Screen….
    @objc optional func shareMyScreen(_ sender: Any?)
    /// Conversation › Next Conversation ⌃Tab.
    @objc optional func nextConversation(_ sender: Any?)
    /// Conversation › Previous Conversation ⌃⇧Tab.
    @objc optional func previousConversation(_ sender: Any?)
    /// Conversation › Next Unread ⌥⇧↓.
    @objc optional func nextUnreadConversation(_ sender: Any?)
    /// Conversation › Previous Unread ⌥⇧↑.
    @objc optional func previousUnreadConversation(_ sender: Any?)
    /// Conversation › Go to Favourite › Favourite 1 to 9 ⌘1 to ⌘9, the item's tag naming the pin's place.
    @objc optional func goToPinned(_ sender: Any?)
    /// Conversation › Go to Favourite › First Conversation After Favourites ⌥⌘1.
    @objc optional func goToFirstUnpinned(_ sender: Any?)
    /// Conversation › Jump to Latest ⌘↓.
    @objc optional func jumpToLatest(_ sender: Any?)
    /// Conversation › Jump to First Unread ⇧PageUp.
    @objc optional func jumpToFirstUnread(_ sender: Any?)
    /// Conversation › Jump to Date… ⇧⌘T.
    @objc optional func jumpToDate(_ sender: Any?)
    /// Conversation › Back ⌘[.
    @objc optional func goBack(_ sender: Any?)
    /// Conversation › Forward ⌘].
    @objc optional func goForward(_ sender: Any?)
    /// Conversation › Verify Alice….
    @objc optional func verifyPerson(_ sender: Any?)
    /// Conversation › Leave Conversation….
    @objc optional func leaveConversation(_ sender: Any?)
    /// Conversation › Forget Conversation… (over a held conversation).
    @objc optional func forgetConversation(_ sender: Any?)
    /// Conversation › Remove from List… (over a held conversation, where Forget is not offered).
    @objc optional func removeFromList(_ sender: Any?)
    /// Format › Bold ⌘B (the composer, through the responder chain).
    @objc optional func toggleComposerBold(_ sender: Any?)
    /// Format › Italic ⌘I (the composer).
    @objc optional func toggleComposerItalic(_ sender: Any?)
    /// Format › Underline ⌘U (the composer).
    @objc optional func toggleComposerUnderline(_ sender: Any?)
    /// Format › Strikethrough ⇧⌘X (the composer).
    @objc optional func toggleComposerStrikethrough(_ sender: Any?)
    /// Format › Add Link… ⇧⌘U (the composer).
    @objc optional func insertComposerLink(_ sender: Any?)
    /// Format › Inline Code ⇧⌘C (the composer).
    @objc optional func toggleComposerInlineCode(_ sender: Any?)
    /// Format › Quote ⇧⌘9 (the composer).
    @objc optional func toggleComposerQuote(_ sender: Any?)
    /// Format › Bulleted List ⇧⌘8 (the composer).
    @objc optional func toggleComposerBulletedList(_ sender: Any?)
    /// Format › Numbered List ⇧⌘7 (the composer).
    @objc optional func toggleComposerNumberedList(_ sender: Any?)
    /// Format › Code Block ⌥⇧⌘C (the composer).
    @objc optional func toggleComposerCodeBlock(_ sender: Any?)
    /// Window › Fabric ⌘0: brings the main window forward.
    @objc optional func showMainWindow(_ sender: Any?)
    /// Window › Call Window.
    @objc optional func showCallWindow(_ sender: Any?)
    /// Window › Answer Call ⌃⌘A: answers the call ringing for the user.
    @objc optional func answerCall(_ sender: Any?)
    /// Window › Decline Call ⌃⌘X: declines the call ringing for the user.
    @objc optional func declineCall(_ sender: Any?)
    /// Help › Fabric Help.
    @objc optional func showFabricHelp(_ sender: Any?)
    /// Opens the existing shortcut reference from Help.
    @objc optional func showKeyboardShortcuts(_ sender: Any?)
    /// Help › Export Logs….
    @objc optional func exportLogs(_ sender: Any?)
    /// Help › Report a Problem….
    @objc optional func reportProblem(_ sender: Any?)
    /// Help › Contact Server Support….
    @objc optional func contactServerSupport(_ sender: Any?)
}

/// One action of `FabricMenuActions`, as a value: the menu table, the router's registrations and the checks name actions
/// by it, so a selector is spelled once.
nonisolated package enum FabricMenuAction: String, CaseIterable, Sendable, Hashable {
    /// `openSettings(_:)`.
    case openSettings
    /// `newMessage(_:)`.
    case newMessage
    /// `newGroupOrRoom(_:)`.
    case newGroupOrRoom
    /// `createSpace(_:)`.
    case createSpace
    /// `browsePublicRooms(_:)`.
    case browsePublicRooms
    /// `openLink(_:)`.
    case openLink
    /// `pasteAsFormattedMarkdown(_:)`.
    case pasteAsFormattedMarkdown
    /// `searchConversations(_:)`.
    case searchConversations
    /// `findInConversation(_:)`.
    case findInConversation
    /// `toggleListPane(_:)`.
    case toggleListPane
    /// `toggleDetails(_:)`.
    case toggleDetails
    /// `showMessagesScope(_:)`.
    case showMessagesScope
    /// `showSpace(_:)`.
    case showSpace
    /// `showUnread(_:)`.
    case showUnread
    /// `showPeople(_:)`.
    case showPeople
    /// `showMentions(_:)`.
    case showMentions
    /// The Activity inbox.
    case showActivity
    /// `showAllUnreads(_:)`.
    case showAllUnreads
    /// `showThreads(_:)`.
    case showThreads
    /// `toggleShowTimes(_:)`.
    case toggleShowTimes
    /// `toggleJoinsAndLeaves(_:)`.
    case toggleJoinsAndLeaves
    /// `makeTextBigger(_:)`.
    case makeTextBigger
    /// `makeTextSmaller(_:)`.
    case makeTextSmaller
    /// `makeTextActualSize(_:)`.
    case makeTextActualSize
    /// `reply(_:)`.
    case reply
    /// `replyInThread(_:)`.
    case replyInThread
    /// `tapback(_:)`.
    case tapback
    /// `editLastMessage(_:)`.
    case editLastMessage
    /// `toggleRead(_:)`.
    case toggleRead
    /// `toggleAlerts(_:)`.
    case toggleAlerts
    /// `togglePin(_:)`.
    case togglePin
    /// `toggleLowPriority(_:)`.
    case toggleLowPriority
    /// `toggleUserTag(_:)`.
    case toggleUserTag
    /// `newTag(_:)`.
    case newTag
    /// `copyConversationLink(_:)`.
    case copyConversationLink
    /// `startVideoCall(_:)`.
    case startVideoCall
    /// `startVoiceCall(_:)`.
    case startVoiceCall
    /// `shareMyScreen(_:)`.
    case shareMyScreen
    /// `nextConversation(_:)`.
    case nextConversation
    /// `previousConversation(_:)`.
    case previousConversation
    /// `nextUnreadConversation(_:)`.
    case nextUnreadConversation
    /// `previousUnreadConversation(_:)`.
    case previousUnreadConversation
    /// `goToPinned(_:)`.
    case goToPinned
    /// `goToFirstUnpinned(_:)`.
    case goToFirstUnpinned
    /// `jumpToLatest(_:)`.
    case jumpToLatest
    /// `jumpToFirstUnread(_:)`.
    case jumpToFirstUnread
    /// `jumpToDate(_:)`.
    case jumpToDate
    /// `goBack(_:)`.
    case goBack
    /// `goForward(_:)`.
    case goForward
    /// `verifyPerson(_:)`.
    case verifyPerson
    /// `leaveConversation(_:)`.
    case leaveConversation
    /// `forgetConversation(_:)`.
    case forgetConversation
    /// `removeFromList(_:)`.
    case removeFromList
    /// `toggleComposerBold(_:)`.
    case toggleComposerBold
    /// `toggleComposerItalic(_:)`.
    case toggleComposerItalic
    /// `toggleComposerUnderline(_:)`.
    case toggleComposerUnderline
    /// `toggleComposerStrikethrough(_:)`.
    case toggleComposerStrikethrough
    /// `insertComposerLink(_:)`.
    case insertComposerLink
    /// `toggleComposerInlineCode(_:)`.
    case toggleComposerInlineCode
    /// `toggleComposerQuote(_:)`.
    case toggleComposerQuote
    /// `toggleComposerBulletedList(_:)`.
    case toggleComposerBulletedList
    /// `toggleComposerNumberedList(_:)`.
    case toggleComposerNumberedList
    /// `toggleComposerCodeBlock(_:)`.
    case toggleComposerCodeBlock
    /// `showMainWindow(_:)`.
    case showMainWindow
    /// `showCallWindow(_:)`.
    case showCallWindow
    /// `answerCall(_:)`.
    case answerCall
    /// `declineCall(_:)`.
    case declineCall
    /// `showFabricHelp(_:)`.
    case showFabricHelp
    /// `showKeyboardShortcuts(_:)`.
    case showKeyboardShortcuts
    /// `exportLogs(_:)`.
    case exportLogs
    /// `reportProblem(_:)`.
    case reportProblem
    /// `contactServerSupport(_:)`.
    case contactServerSupport

    /// The Objective-C selector the menu item sends: the case's name with one unnamed argument.
    package var selector: Selector {
        NSSelectorFromString("\(rawValue):")
    }

    /// The action a menu item's selector names, if it is one of these.
    package init?(selector: Selector) {
        let name = NSStringFromSelector(selector)
        guard name.hasSuffix(":") else {
            return nil
        }
        self.init(rawValue: String(name.dropLast()))
    }

    /// The items of the Fabric, Window and Help menus, which act on the app rather than on the main window: they keep
    /// working under a sheet on the window and after Close Window (DESIGN.md 3.29.2), while every other item is
    /// disabled under a sheet.
    package static let appWide: Set<FabricMenuAction> = [
        .openSettings, .showMainWindow, .showCallWindow, .answerCall, .declineCall, .showFabricHelp, .showKeyboardShortcuts, .exportLogs, .reportProblem,
        .contactServerSupport,
    ]

    /// How AppKit reaches the action's responder.
    package var routing: FabricMenuRouting {
        switch self {
        case .pasteAsFormattedMarkdown, .toggleComposerBold, .toggleComposerItalic, .toggleComposerUnderline, .toggleComposerStrikethrough,
            .insertComposerLink, .toggleComposerInlineCode, .toggleComposerQuote,
            .toggleComposerBulletedList, .toggleComposerNumberedList, .toggleComposerCodeBlock:
            .focusedText
        default:
            .registered
        }
    }
}

/// How an action reaches the responder that carries it out.
nonisolated package enum FabricMenuRouting: Sendable, Hashable {
    /// Through the window's `FabricMenuRouter`: the responder registered for the action, whatever has focus.
    case registered
    /// Through the responder chain to the focused text view (the composer's formatting actions), as the text system's
    /// own actions are.
    case focusedText
}

/// Whether a menu item gated by a server fact is drawn (DESIGN.md 3.29, CR-W14-25): answered by the responder
/// registered for its action, asked from the menu's `menuNeedsUpdate(_:)`.
nonisolated package enum FabricMenuPresence: Sendable, Hashable {
    /// The item is drawn (enabled or not, as validation says).
    case shown
    /// The fact says there is nothing to do: the item is hidden, not disabled.
    case absent
}

/// A responder that decides whether its gated items are drawn at all (Help › Contact Server Support…, the four message
/// items of the Conversation menu): the shell asks it each time the menu opens.
@MainActor package protocol FabricMenuVisibility: AnyObject {
    /// Whether `action`'s item is drawn now.
    func menuPresence(of action: FabricMenuAction) -> FabricMenuPresence
}

/// Sending an action from a control.
extension FabricMenuAction {
    /// Sends the action from `view` through its own window's chain and delegate, so a press reaches it while not key.
    @MainActor
    @discardableResult
    package func send(from view: NSView) -> Bool {
        let app = NSApplication.shared
        guard let window = unsafe view.window else { return app.sendAction(selector, to: nil, from: view) }
        var responder: NSResponder? = window.firstResponder ?? window
        while let current = responder {
            if current.responds(to: selector) { return app.sendAction(selector, to: current, from: view) }
            responder = unsafe current.nextResponder
        }
        if let delegate = window.delegate, delegate.responds(to: selector) { return app.sendAction(selector, to: delegate, from: view) }
        return app.sendAction(selector, to: nil, from: view)
    }
}

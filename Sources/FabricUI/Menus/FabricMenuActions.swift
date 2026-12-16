package import AppKit

/// A Fabric menu action. Its raw value is the Objective-C selector stem AppKit dispatches.
nonisolated package enum FabricMenuAction: String, CaseIterable, Sendable, Hashable {
    case openSettings
    case newMessage
    case newGroupOrRoom
    case createSpace
    case browsePublicRooms
    case openLink
    case pasteAsFormattedMarkdown
    case searchConversations
    case findInConversation
    case toggleListPane
    case toggleDetails
    case showMessagesScope
    case showSpace
    case showUnread
    case showPeople
    case showMentions
    /// The Activity inbox.
    case showActivity
    case showAllUnreads
    case showThreads
    case toggleJoinsAndLeaves
    case makeTextBigger
    case makeTextSmaller
    case makeTextActualSize
    case reply
    case replyInThread
    case tapback
    case editLastMessage
    case toggleRead
    case toggleAlerts
    case togglePin
    case toggleLowPriority
    case copyConversationLink
    case startVideoCall
    case startVoiceCall
    case shareMyScreen
    case nextConversation
    case previousConversation
    case nextUnreadConversation
    case previousUnreadConversation
    case goToPinned
    case goToFirstUnpinned
    case jumpToLatest
    case jumpToFirstUnread
    case jumpToDate
    case goBack
    case goForward
    case verifyPerson
    case leaveConversation
    case forgetConversation
    case removeFromList
    case toggleComposerBold
    case toggleComposerItalic
    case toggleComposerUnderline
    case toggleComposerStrikethrough
    case insertComposerLink
    case toggleComposerInlineCode
    case toggleComposerQuote
    case toggleComposerBulletedList
    case toggleComposerNumberedList
    case toggleComposerCodeBlock
    case showMainWindow
    case showCallWindow
    case answerCall
    case declineCall
    case showFabricHelp
    case showKeyboardShortcuts
    case exportLogs
    case reportProblem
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
            .window
        }
    }
}

/// How an action reaches the responder that carries it out.
nonisolated package enum FabricMenuRouting: Sendable, Hashable {
    /// The main window handles the action independently of focus.
    case window
    /// Through the responder chain to the focused text view (the composer's formatting actions), as the text system's
    /// own actions are.
    case focusedText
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

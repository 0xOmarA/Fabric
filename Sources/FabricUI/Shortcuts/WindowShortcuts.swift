internal import AppKit
internal import FabricStrings

/// Commands already wired through Fabric's menu and responder chain.
nonisolated package enum WindowShortcuts {
    /// menuAbout command.
    package static let about = ShortcutCommand(
        "window.about", title: .key(.menuAbout), keys: [],
        action: .responderChain("showAboutFabric:", tag: 0))

    /// menuSettings command.
    package static let settings = ShortcutCommand(
        "window.settings", title: .key(.menuSettings), keys: [MenuKeyEquivalent(",", [.command])], slackRows: [4],
        action: .fabric(.openSettings, tag: 0), trace: .windowAndNavigation)

    /// menuHideFabric command.
    package static let hideFabric = ShortcutCommand(
        "window.hideFabric", title: .key(.menuHideFabric), keys: [MenuKeyEquivalent("h", [.command])], slackRows: [104],
        action: .responderChain("hide:", tag: 0))

    /// menuHideOthers command.
    package static let hideOthers = ShortcutCommand(
        "window.hideOthers", title: .key(.menuHideOthers), keys: [MenuKeyEquivalent("h", [.command, .option])], slackRows: [105],
        action: .responderChain("hideOtherApplications:", tag: 0))

    /// menuShowAll command.
    package static let showAll = ShortcutCommand(
        "window.showAll", title: .key(.menuShowAll), keys: [],
        action: .responderChain("unhideAllApplications:", tag: 0))

    /// menuQuit command.
    package static let quit = ShortcutCommand(
        "window.quit", title: .key(.menuQuit), keys: [MenuKeyEquivalent("q", [.command])], slackRows: [21],
        action: .responderChain("terminate:", tag: 0))

    /// menuNewMessage command.
    package static let newMessage = ShortcutCommand(
        "window.newMessage", title: .key(.menuNewMessage), keys: [MenuKeyEquivalent("n", [.command])], slackRows: [1],
        action: .fabric(.newMessage, tag: 0), trace: .feature("Direct messages, New Message"))

    /// menuNewGroupOrRoom command.
    package static let newGroupOrRoom = ShortcutCommand(
        "window.newGroupOrRoom", title: .key(.menuNewGroupOrRoom), keys: [],
        action: .fabric(.newGroupOrRoom, tag: 0), trace: .feature("Room creation"))

    /// menuCreateSpace command.
    package static let createSpace = ShortcutCommand(
        "window.createSpace", title: .key(.menuCreateSpace), keys: [],
        action: .fabric(.createSpace, tag: 0), trace: .feature("Managing a space's conversations"))

    /// menuBrowsePublicRooms command.
    package static let browsePublicRooms = ShortcutCommand(
        "window.browsePublicRooms", title: .key(.menuBrowsePublicRooms), keys: [MenuKeyEquivalent("l", [.command, .shift])], slackRows: [34],
        action: .fabric(.browsePublicRooms, tag: 0), trace: .feature("Directory and aliases"))

    /// menuOpenLink command.
    package static let openLink = ShortcutCommand(
        "window.openLink", title: .key(.menuOpenLink), keys: [],
        action: .fabric(.openLink, tag: 0), trace: .feature("Opening a linked or searched message"))

    /// menuCloseWindow command.
    package static let closeWindow = ShortcutCommand(
        "window.closeWindow", title: .key(.menuCloseWindow), keys: [MenuKeyEquivalent("w", [.command])], slackRows: [18],
        action: .responderChain("performClose:", tag: 0))

    /// menuUndo command.
    package static let undo = ShortcutCommand(
        "window.undo", title: .key(.menuUndo), keys: [MenuKeyEquivalent("z", [.command])], slackRows: [77, 106],
        action: .responderChain("undo:", tag: 0))

    /// menuRedo command.
    package static let redo = ShortcutCommand(
        "window.redo", title: .key(.menuRedo), keys: [MenuKeyEquivalent("z", [.command, .shift])], slackRows: [107],
        action: .responderChain("redo:", tag: 0))

    /// menuCut command.
    package static let cut = ShortcutCommand(
        "window.cut", title: .key(.menuCut), keys: [MenuKeyEquivalent("x", [.command])], slackRows: [108],
        action: .responderChain("cut:", tag: 0))

    /// menuCopy command.
    package static let copy = ShortcutCommand(
        "window.copy", title: .key(.menuCopy), keys: [MenuKeyEquivalent("c", [.command])], slackRows: [109],
        action: .responderChain("copy:", tag: 0))

    /// menuPaste command.
    package static let paste = ShortcutCommand(
        "window.paste", title: .key(.menuPaste), keys: [MenuKeyEquivalent("v", [.command])], slackRows: [99],
        action: .responderChain("paste:", tag: 0))

    /// menuPasteAndMatchStyle command.
    package static let pasteAndMatchStyle = ShortcutCommand(
        "window.pasteAndMatchStyle", title: .key(.menuPasteAndMatchStyle), keys: [MenuKeyEquivalent("v", [.command, .option, .shift])], slackRows: [110],
        action: .responderChain("pasteAsPlainText:", tag: 0))

    /// menuPasteAsMarkdown command.
    package static let pasteAsMarkdown = ShortcutCommand(
        "window.pasteAsMarkdown", title: .key(.menuPasteAsMarkdown), keys: [],
        action: .fabric(.pasteAsFormattedMarkdown, tag: 0), trace: .feature("Text, emote, notice messages"))

    /// menuDelete command.
    package static let delete = ShortcutCommand(
        "window.delete", title: .key(.menuDelete), keys: [],
        action: .responderChain("delete:", tag: 0))

    /// menuSelectAll command.
    package static let selectAll = ShortcutCommand(
        "window.selectAll", title: .key(.menuSelectAll), keys: [MenuKeyEquivalent("a", [.command])], slackRows: [111],
        action: .responderChain("selectAll:", tag: 0))

    /// menuSearch command.
    package static let search = ShortcutCommand(
        "window.search", title: .key(.menuSearch), keys: [MenuKeyEquivalent("f", [.command])],
        action: .fabric(.searchConversations, tag: 0), trace: .feature("Search (local and server)"))

    /// menuFindInConversation command.
    package static let findInConversation = ShortcutCommand(
        "window.findInConversation", title: .key(.menuFindInConversation), keys: [MenuKeyEquivalent("f", [.command, .option])],
        action: .fabric(.findInConversation, tag: 0), trace: .feature("Search (local and server)"))

    /// menuFindNext command.
    package static let findNext = ShortcutCommand(
        "window.findNext", title: .key(.menuFindNext), keys: [MenuKeyEquivalent("g", [.command])],
        action: .responderChain("performTextFinderAction:", tag: NSTextFinder.Action.nextMatch.rawValue))

    /// menuFindPrevious command.
    package static let findPrevious = ShortcutCommand(
        "window.findPrevious", title: .key(.menuFindPrevious), keys: [MenuKeyEquivalent("g", [.command, .shift])],
        action: .responderChain("performTextFinderAction:", tag: NSTextFinder.Action.previousMatch.rawValue))

    /// menuUseSelectionForFind command.
    package static let useSelectionForFind = ShortcutCommand(
        "window.useSelectionForFind", title: .key(.menuUseSelectionForFind), keys: [],
        action: .responderChain("performTextFinderAction:", tag: NSTextFinder.Action.setSearchString.rawValue))

    /// menuShowSpelling command.
    package static let showSpelling = ShortcutCommand(
        "window.showSpelling", title: .key(.menuShowSpelling), keys: [MenuKeyEquivalent(":", [.command])],
        action: .responderChain("showGuessPanel:", tag: 0))

    /// menuCheckDocument command.
    package static let checkDocument = ShortcutCommand(
        "window.checkDocument", title: .key(.menuCheckDocument), keys: [MenuKeyEquivalent(";", [.command])],
        action: .responderChain("checkSpelling:", tag: 0))

    /// menuCheckSpellingWhileTyping command.
    package static let checkSpellingWhileTyping = ShortcutCommand(
        "window.checkSpellingWhileTyping", title: .key(.menuCheckSpellingWhileTyping), keys: [],
        action: .responderChain("toggleContinuousSpellChecking:", tag: 0))

    /// menuCheckGrammar command.
    package static let checkGrammar = ShortcutCommand(
        "window.checkGrammar", title: .key(.menuCheckGrammar), keys: [],
        action: .responderChain("toggleGrammarChecking:", tag: 0))

    /// menuCorrectSpelling command.
    package static let correctSpelling = ShortcutCommand(
        "window.correctSpelling", title: .key(.menuCorrectSpelling), keys: [],
        action: .responderChain("toggleAutomaticSpellingCorrection:", tag: 0))

    /// menuShowSubstitutions command.
    package static let showSubstitutions = ShortcutCommand(
        "window.showSubstitutions", title: .key(.menuShowSubstitutions), keys: [],
        action: .responderChain("orderFrontSubstitutionsPanel:", tag: 0))

    /// menuSmartCopyPaste command.
    package static let smartCopyPaste = ShortcutCommand(
        "window.smartCopyPaste", title: .key(.menuSmartCopyPaste), keys: [],
        action: .responderChain("toggleSmartInsertDelete:", tag: 0))

    /// menuSmartQuotes command.
    package static let smartQuotes = ShortcutCommand(
        "window.smartQuotes", title: .key(.menuSmartQuotes), keys: [],
        action: .responderChain("toggleAutomaticQuoteSubstitution:", tag: 0))

    /// menuSmartDashes command.
    package static let smartDashes = ShortcutCommand(
        "window.smartDashes", title: .key(.menuSmartDashes), keys: [],
        action: .responderChain("toggleAutomaticDashSubstitution:", tag: 0))

    /// menuSmartLinks command.
    package static let smartLinks = ShortcutCommand(
        "window.smartLinks", title: .key(.menuSmartLinks), keys: [],
        action: .responderChain("toggleAutomaticLinkDetection:", tag: 0))

    /// menuTextReplacement command.
    package static let textReplacement = ShortcutCommand(
        "window.textReplacement", title: .key(.menuTextReplacement), keys: [],
        action: .responderChain("toggleAutomaticTextReplacement:", tag: 0))

    /// menuStartSpeaking command.
    package static let startSpeaking = ShortcutCommand(
        "window.startSpeaking", title: .key(.menuStartSpeaking), keys: [],
        action: .responderChain("startSpeaking:", tag: 0))

    /// menuStopSpeaking command.
    package static let stopSpeaking = ShortcutCommand(
        "window.stopSpeaking", title: .key(.menuStopSpeaking), keys: [],
        action: .responderChain("stopSpeaking:", tag: 0))

    /// menuEmojiAndSymbols command.
    package static let emojiAndSymbols = ShortcutCommand(
        "window.emojiAndSymbols", title: .key(.menuEmojiAndSymbols), keys: [MenuKeyEquivalent(" ", [.command, .control])],
        action: .responderChain("orderFrontCharacterPalette:", tag: 0))

    /// menuShowSidebar command.
    package static let showSidebar = ShortcutCommand(
        "window.showSidebar", title: .key(.menuShowSidebar), keys: [MenuKeyEquivalent("d", [.command, .shift]), MenuKeyEquivalent("s", [.command, .control])], slackRows: [119],
        action: .fabric(.toggleListPane, tag: 0), trace: .windowAndNavigation)

    /// menuShowDetails command.
    package static let showDetails = ShortcutCommand(
        "window.showDetails", title: .key(.menuShowDetails), keys: [],
        action: .fabric(.toggleDetails, tag: 0), trace: .windowAndNavigation)

    /// menuMessagesScope command.
    package static let messagesScope = ShortcutCommand(
        "window.messagesScope", title: .key(.menuMessagesScope), keys: [MenuKeyEquivalent("1", [.control]), MenuKeyEquivalent("1", [.command, .control])], scope: .windowOutsideConversationTabs, slackRows: [29],
        action: .fabric(.showMessagesScope, tag: 0), trace: .feature("Spaces"))

    /// menuUnreadFilter command.
    package static let unreadFilter = ShortcutCommand(
        "window.unreadFilter", title: .key(.menuUnreadFilter), keys: [],
        action: .fabric(.showUnread, tag: 0), trace: .feature("Mark as Unread"))

    /// menuPeopleFilter command.
    package static let peopleFilter = ShortcutCommand(
        "window.peopleFilter", title: .key(.menuPeopleFilter), keys: [MenuKeyEquivalent("k", [.command, .shift]), MenuKeyEquivalent("8", [.command, .control])], slackRows: [30],
        action: .fabric(.showPeople, tag: 0), trace: .feature("Direct messages, New Message"))

    /// menuMentionsFilter command.
    package static let mentionsFilter = ShortcutCommand(
        "window.mentionsFilter", title: .key(.menuMentionsFilter), keys: [MenuKeyEquivalent("m", [.command, .shift]), MenuKeyEquivalent("9", [.command, .control])], slackRows: [31],
        action: .fabric(.showMentions, tag: 0), trace: .feature("Mentions list"))

    /// menuThreads command.
    package static let threads = ShortcutCommand(
        "window.threads", title: .key(.menuThreads), keys: [MenuKeyEquivalent("t", [.command, .shift])], slackRows: [33],
        action: .fabric(.showThreads, tag: 0), trace: .feature("Threads and the thread list"))

    /// menuShowJoinsAndLeaves command.
    package static let showJoinsAndLeaves = ShortcutCommand(
        "window.showJoinsAndLeaves", title: .key(.menuShowJoinsAndLeaves), keys: [],
        action: .fabric(.toggleJoinsAndLeaves, tag: 0), trace: .feature("System lines for membership changes"))

    /// menuBigger command.
    package static let bigger = ShortcutCommand(
        "window.bigger", title: .key(.menuBigger), keys: [MenuKeyEquivalent("+", [.command])], slackRows: [115],
        action: .fabric(.makeTextBigger, tag: 0), trace: .feature("Message text size"))

    /// menuSmaller command.
    package static let smaller = ShortcutCommand(
        "window.smaller", title: .key(.menuSmaller), keys: [MenuKeyEquivalent("-", [.command])], slackRows: [116],
        action: .fabric(.makeTextSmaller, tag: 0), trace: .feature("Message text size"))

    /// menuActualSize command.
    package static let actualSize = ShortcutCommand(
        "window.actualSize", title: .key(.menuActualSize), keys: [MenuKeyEquivalent("0", [.command])], slackRows: [114],
        action: .fabric(.makeTextActualSize, tag: 0), trace: .feature("Message text size"))

    /// menuEnterFullScreen command.
    package static let enterFullScreen = ShortcutCommand(
        "window.enterFullScreen", title: .key(.menuEnterFullScreen), keys: [MenuKeyEquivalent("f", [.command, .control])], slackRows: [17],
        action: .responderChain("toggleFullScreen:", tag: 0))

    /// menuReplyEllipsis command.
    package static let replyEllipsis = ShortcutCommand(
        "window.replyEllipsis", title: .key(.menuReplyEllipsis), keys: [],
        action: .fabric(.reply, tag: 0), trace: .feature("Rich replies of every content kind"))

    /// menuReplyInThreadEllipsis command.
    package static let replyInThreadEllipsis = ShortcutCommand(
        "window.replyInThreadEllipsis", title: .key(.menuReplyInThreadEllipsis), keys: [],
        action: .fabric(.replyInThread, tag: 0), trace: .feature("Threads and the thread list"))

    /// menuTapback command.
    package static let tapback = ShortcutCommand(
        "window.tapback", title: .key(.menuTapback), keys: [],
        action: .fabric(.tapback, tag: 0), trace: .feature("Reactions, and taking one back"))

    /// menuEditLastMessage command.
    package static let editLastMessage = ShortcutCommand(
        "window.editLastMessage", title: .key(.menuEditLastMessage), keys: [MenuKeyEquivalent("e", [.command])],
        action: .fabric(.editLastMessage, tag: 0), trace: .feature("Edits and edit history"))

    /// menuMarkAsRead command.
    package static let markAsRead = ShortcutCommand(
        "window.markAsRead", title: .key(.menuMarkAsRead), keys: [MenuKeyEquivalent("u", [.command, .shift])], scope: .windowOutsideComposer,
        action: .fabric(.toggleRead, tag: 0), trace: .feature("Mark as Unread"))

    /// menuHideAlerts command.
    package static let hideAlerts = ShortcutCommand(
        "window.hideAlerts", title: .key(.menuHideAlerts), keys: [],
        action: .fabric(.toggleAlerts, tag: 0), trace: .feature("Hide Alerts for any conversation"))

    /// menuPin command.
    package static let pin = ShortcutCommand(
        "window.pin", title: .key(.menuPin), keys: [],
        action: .fabric(.togglePin, tag: 0), trace: .feature("Favourites and low priority"))

    /// menuMoveToLowPriority command.
    package static let moveToLowPriority = ShortcutCommand(
        "window.moveToLowPriority", title: .key(.menuMoveToLowPriority), keys: [],
        action: .fabric(.toggleLowPriority, tag: 0), trace: .feature("Move to Low Priority and back"))

    /// menuCopyConversationLink command.
    package static let copyConversationLink = ShortcutCommand(
        "window.copyConversationLink", title: .key(.menuCopyConversationLink), keys: [],
        action: .fabric(.copyConversationLink, tag: 0), trace: .feature("Copy Link to Conversation"))

    /// menuStartVideoCall command.
    package static let startVideoCall = ShortcutCommand(
        "window.startVideoCall", title: .key(.menuStartVideoCall), keys: [],
        action: .fabric(.startVideoCall, tag: 0), trace: .feature("Calls (voice and video)"))

    /// menuStartVoiceCall command.
    package static let startVoiceCall = ShortcutCommand(
        "window.startVoiceCall", title: .key(.menuStartVoiceCall), keys: [],
        action: .fabric(.startVoiceCall, tag: 0), trace: .feature("Calls (voice and video)"))

    /// menuShareMyScreen command.
    package static let shareMyScreen = ShortcutCommand(
        "window.shareMyScreen", title: .key(.menuShareMyScreen), keys: [],
        action: .fabric(.shareMyScreen, tag: 0), trace: .feature("Share My Screen"))

    /// menuNextConversation command.
    package static let nextConversation = ShortcutCommand(
        "window.nextConversation", title: .key(.menuNextConversation), keys: [MenuKeyEquivalent(MenuKeyEquivalent.downArrow, [.option])], slackRows: [26],
        action: .fabric(.nextConversation, tag: 0), trace: .windowAndNavigation)

    /// menuPreviousConversation command.
    package static let previousConversation = ShortcutCommand(
        "window.previousConversation", title: .key(.menuPreviousConversation), keys: [MenuKeyEquivalent(MenuKeyEquivalent.upArrow, [.option])], slackRows: [25],
        action: .fabric(.previousConversation, tag: 0), trace: .windowAndNavigation)

    /// menuNextUnread command.
    package static let nextUnread = ShortcutCommand(
        "window.nextUnread", title: .key(.menuNextUnread), keys: [MenuKeyEquivalent(MenuKeyEquivalent.downArrow, [.option, .shift])], slackRows: [24],
        action: .fabric(.nextUnreadConversation, tag: 0), trace: .windowAndNavigation)

    /// menuPreviousUnread command.
    package static let previousUnread = ShortcutCommand(
        "window.previousUnread", title: .key(.menuPreviousUnread), keys: [MenuKeyEquivalent(MenuKeyEquivalent.upArrow, [.option, .shift])], slackRows: [23],
        action: .fabric(.previousUnreadConversation, tag: 0), trace: .windowAndNavigation)

    /// menuFirstUnpinned command.
    package static let firstUnpinned = ShortcutCommand(
        "window.firstUnpinned", title: .key(.menuFirstUnpinned), keys: [],
        action: .fabric(.goToFirstUnpinned, tag: 0), trace: .feature("Favourites and low priority"))

    /// menuJumpToLatest command.
    package static let jumpToLatest = ShortcutCommand(
        "window.jumpToLatest", title: .key(.menuJumpToLatest), keys: [MenuKeyEquivalent(MenuKeyEquivalent.downArrow, [.command])],
        action: .fabric(.jumpToLatest, tag: 0), trace: .windowAndNavigation)

    /// menuJumpToFirstUnread command.
    package static let jumpToFirstUnread = ShortcutCommand(
        "window.jumpToFirstUnread", title: .key(.menuJumpToFirstUnread), keys: [MenuKeyEquivalent(MenuKeyEquivalent.pageUp, [.shift])],
        action: .fabric(.jumpToFirstUnread, tag: 0), trace: .feature("Read marker"))

    /// menuJumpToDate command.
    package static let jumpToDate = ShortcutCommand(
        "window.jumpToDate", title: .key(.menuJumpToDate), keys: [],
        action: .fabric(.jumpToDate, tag: 0), trace: .feature("Jump to date"))

    /// menuBack command.
    package static let back = ShortcutCommand(
        "window.back", title: .key(.menuBack), keys: [MenuKeyEquivalent("[", [.command])], slackRows: [27],
        action: .fabric(.goBack, tag: 0), trace: .windowAndNavigation)

    /// menuForward command.
    package static let forward = ShortcutCommand(
        "window.forward", title: .key(.menuForward), keys: [MenuKeyEquivalent("]", [.command])], slackRows: [28],
        action: .fabric(.goForward, tag: 0), trace: .windowAndNavigation)

    /// menuVerify command.
    package static let verify = ShortcutCommand(
        "window.verify", title: .key(.menuVerify), keys: [],
        action: .fabric(.verifyPerson, tag: 0), trace: .feature("Encryption, verification, recovery, devices"))

    /// menuLeaveConversation command.
    package static let leaveConversation = ShortcutCommand(
        "window.leaveConversation", title: .key(.menuLeaveConversation), keys: [],
        action: .fabric(.leaveConversation, tag: 0), trace: .windowAndNavigation)

    /// menuForgetConversation command.
    package static let forgetConversation = ShortcutCommand(
        "window.forgetConversation", title: .key(.menuForgetConversation), keys: [],
        action: .fabric(.forgetConversation, tag: 0), trace: .feature("Forget a conversation the account left"))

    /// menuRemoveFromList command.
    package static let removeFromList = ShortcutCommand(
        "window.removeFromList", title: .key(.menuRemoveFromList), keys: [],
        action: .fabric(.removeFromList, tag: 0), trace: .feature("Forget a conversation the account left"))

    /// menuMinimize command.
    package static let minimize = ShortcutCommand(
        "window.minimize", title: .key(.menuMinimize), keys: [MenuKeyEquivalent("m", [.command])], slackRows: [117],
        action: .responderChain("performMiniaturize:", tag: 0))

    /// menuZoom command.
    package static let zoom = ShortcutCommand(
        "window.zoom", title: .key(.menuZoom), keys: [],
        action: .responderChain("performZoom:", tag: 0))

    /// menuFabricWindow command.
    package static let fabricWindow = ShortcutCommand(
        "window.fabricWindow", title: .key(.menuFabricWindow), keys: [],
        action: .fabric(.showMainWindow, tag: 0), trace: .windowAndNavigation)

    /// menuCallWindow command.
    package static let callWindow = ShortcutCommand(
        "window.callWindow", title: .key(.menuCallWindow), keys: [],
        action: .fabric(.showCallWindow, tag: 0), trace: .feature("Calls (voice and video)"))

    /// menuAnswerCall command.
    package static let answerCall = ShortcutCommand(
        "window.answerCall", title: .key(.menuAnswerCall), keys: [MenuKeyEquivalent("a", [.command, .control])],
        action: .fabric(.answerCall, tag: 0), trace: .feature("Calls (voice and video)"))

    /// menuDeclineCall command.
    package static let declineCall = ShortcutCommand(
        "window.declineCall", title: .key(.menuDeclineCall), keys: [MenuKeyEquivalent("x", [.command, .control])],
        action: .fabric(.declineCall, tag: 0), trace: .feature("Calls (voice and video)"))

    /// menuFabricHelp command.
    package static let fabricHelp = ShortcutCommand(
        "window.fabricHelp", title: .key(.menuFabricHelp), keys: [MenuKeyEquivalent("/", [.command])], slackRows: [98],
        action: .fabric(.showFabricHelp, tag: 0), trace: .windowAndNavigation)

    /// menuExportLogs command.
    package static let exportLogs = ShortcutCommand(
        "window.exportLogs", title: .key(.menuExportLogs), keys: [],
        action: .fabric(.exportLogs, tag: 0), trace: .feature("Health tiers, quit sheet, export logs"))

    /// menuReportProblem command.
    package static let reportProblem = ShortcutCommand(
        "window.reportProblem", title: .key(.menuReportProblem), keys: [],
        action: .fabric(.reportProblem, tag: 0), trace: .feature("Health tiers, quit sheet, export logs"))

    /// menuContactServerSupport command.
    package static let contactServerSupport = ShortcutCommand(
        "window.contactServerSupport", title: .key(.menuContactServerSupport), keys: [],
        action: .fabric(.contactServerSupport, tag: 0), trace: .feature("Contact Server Support"))

    /// Window › Bring All to Front.
    package static let bringAllToFront = ShortcutCommand(
        "window.bringAllToFront", title: .key(.menuBringAllToFront), keys: [],
        action: .application("arrangeInFront:"))

    /// Filter by one of the rail's numbered spaces.
    package static func space(_ slot: SpaceSlot) -> ShortcutCommand {
        ShortcutCommand(
            "window.space.\(slot.rawValue)", title: .space(slot), keys: [MenuKeyEquivalent(String(slot.rawValue), [.command])], slackRows: [50],
            action: .fabric(.showSpace, tag: slot.rawValue), trace: .feature("Spaces"))
    }

    /// Go to a numbered pinned conversation.
    package static func pinned(_ place: PinnedShortcut) -> ShortcutCommand {
        ShortcutCommand(
            "window.pinned.\(place.rawValue)", title: .pinned(place), keys: [],
            action: .fabric(.goToPinned, tag: place.rawValue), trace: .feature("Favourites and low priority"))
    }

    /// Brings every standard window forward.
    package static let bringAllToFront = ShortcutCommand(
        "window.bringAllToFront", title: .key(.menuBringAllToFront), keys: [],
        action: .application("arrangeInFront:"))

    /// The window's menu commands in declaration order.
    package static let commands: [ShortcutCommand] = [
        about, settings, hideFabric, hideOthers, showAll, quit, newMessage, newGroupOrRoom, createSpace, browsePublicRooms,
        openLink, closeWindow, undo, redo, cut, copy, paste, pasteAndMatchStyle, pasteAsMarkdown, delete, selectAll, search,
        findInConversation, findNext, findPrevious, useSelectionForFind, showSpelling, checkDocument, checkSpellingWhileTyping,
        checkGrammar, correctSpelling, showSubstitutions, smartCopyPaste, smartQuotes, smartDashes, smartLinks, textReplacement,
        startSpeaking, stopSpeaking, emojiAndSymbols, showSidebar, showDetails, messagesScope, unreadFilter, peopleFilter,
        mentionsFilter, threads, showJoinsAndLeaves, bigger, smaller, actualSize, enterFullScreen, replyEllipsis,
        replyInThreadEllipsis, tapback, editLastMessage, markAsRead, hideAlerts, pin, moveToLowPriority, copyConversationLink,
        startVideoCall, startVoiceCall, shareMyScreen, nextConversation, previousConversation, nextUnread, previousUnread,
        firstUnpinned, jumpToLatest, jumpToFirstUnread, jumpToDate, back, forward, verify, leaveConversation, forgetConversation,
        removeFromList, minimize, zoom, fabricWindow, callWindow, answerCall, declineCall, fabricHelp, exportLogs, reportProblem,
        contactServerSupport, bringAllToFront
    ] + SpaceSlot.allCases.map(space) + PinnedShortcut.allCases.map(pinned)
}

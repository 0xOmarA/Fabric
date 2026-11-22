package import AppKit
package import FabricStrings

/// The menu bar as data (DESIGN.md 3.29, ES 1.8.8 as CR-W14-6 changes it): every menu, item, key equivalent, action and
/// trace row, in Messages' order (Fabric, File, Edit, View, Conversation, Format, Window, Help).
///
/// Fabric's own items send a `FabricMenuActions` selector; the text system's and the application's items keep their
/// standard actions (the Format menu's are all the message box's own, with Slack's keys, `ComposerFormat.keyEquivalent`;
/// Find Next and Find Previous are
/// `performTextFinderAction:` with the finder action as tag), except ⌘F, which is Search, ⌘E, which is Edit Last
/// Message, and About Fabric, which sends `showAboutFabric:` to the app delegate: Fabric shows its own About panel,
/// placed on the display the run asks for before it shows (`AboutPanel`), where AppKit's would show unplaced. Each item
/// names the row of DESIGN.md 1.5's feature trace it draws, or `.platform` for a standard item of the system's menus.
nonisolated package enum MenuLayout {
    /// The top-level menus.
    package static let menus: [MenuSpec] = [application, file, edit, view, conversation, format, window, help]

    /// Fabric.
    static let application = MenuSpec(
        title: .menuFabric, role: .application,
        entries: [
            .item(.standard(.menuAbout, "showAboutFabric:", key: nil)),
            .separator,
            .item(.fabric(.menuSettings, .openSettings, MenuKeyEquivalent(",", [.command]), trace: .windowAndNavigation)),
            .separator,
            .services,
            .separator,
            .item(.standard(.menuHideFabric, "hide:", key: MenuKeyEquivalent("h", [.command]))),
            .item(.standard(.menuHideOthers, "hideOtherApplications:", key: MenuKeyEquivalent("h", [.command, .option]))),
            .item(.standard(.menuShowAll, "unhideAllApplications:", key: nil)),
            .separator,
            .item(.standard(.menuQuit, "terminate:", key: MenuKeyEquivalent("q", [.command]))),
        ])

    /// File.
    static let file = MenuSpec(
        title: .menuFile, role: .file,
        entries: [
            .item(.fabric(.menuNewMessage, .newMessage, MenuKeyEquivalent("n", [.command]), trace: .feature("Direct messages, New Message"))),
            .item(.fabric(.menuNewGroupOrRoom, .newGroupOrRoom, MenuKeyEquivalent("n", [.command, .shift]), trace: .feature("Room creation"))),
            .item(.fabric(.menuCreateSpace, .createSpace, nil, trace: .feature("Managing a space's conversations"))),
            .item(.fabric(.menuBrowsePublicRooms, .browsePublicRooms, MenuKeyEquivalent("j", [.command]), trace: .feature("Directory and aliases"))),
            .item(.fabric(.menuOpenLink, .openLink, MenuKeyEquivalent("o", [.command]), trace: .feature("Opening a linked or searched message"))),
            .separator,
            .item(.standard(.menuCloseWindow, "performClose:", key: MenuKeyEquivalent("w", [.command]))),
        ])

    /// Edit.
    static let edit = MenuSpec(
        title: .menuEdit, role: .edit,
        entries: [
            .item(.standard(.menuUndo, "undo:", key: MenuKeyEquivalent("z", [.command]))),
            .item(.standard(.menuRedo, "redo:", key: MenuKeyEquivalent("z", [.command, .shift]))),
            .separator,
            .item(.standard(.menuCut, "cut:", key: MenuKeyEquivalent("x", [.command]))),
            .item(.standard(.menuCopy, "copy:", key: MenuKeyEquivalent("c", [.command]))),
            .item(.standard(.menuPaste, "paste:", key: MenuKeyEquivalent("v", [.command]))),
            .item(.standard(.menuPasteAndMatchStyle, "pasteAsPlainText:", key: MenuKeyEquivalent("v", [.command, .option, .shift]))),
            .item(.fabric(.menuPasteAsMarkdown, .pasteAsFormattedMarkdown, nil, trace: .feature("Text, emote, notice messages"))),
            .item(.standard(.menuDelete, "delete:", key: nil)),
            .item(.standard(.menuSelectAll, "selectAll:", key: MenuKeyEquivalent("a", [.command]))),
            .separator,
            .submenu(
                MenuSpec(
                    title: .menuFind, role: .find,
                    entries: [
                        .item(.fabric(.menuSearch, .searchConversations, MenuKeyEquivalent("f", [.command]), trace: .feature("Search (local and server)"))),
                        .item(
                            .fabric(
                                .menuFindInConversation, .findInConversation, MenuKeyEquivalent("f", [.command, .option]),
                                trace: .feature("Search (local and server)"))),
                        .item(.finder(.menuFindNext, .nextMatch, MenuKeyEquivalent("g", [.command]))),
                        .item(.finder(.menuFindPrevious, .previousMatch, MenuKeyEquivalent("g", [.command, .shift]))),
                        .item(.finder(.menuUseSelectionForFind, .setSearchString, nil)),
                    ])),
            .submenu(
                MenuSpec(
                    title: .menuSpellingAndGrammar, role: .other,
                    entries: [
                        .item(.standard(.menuShowSpelling, "showGuessPanel:", key: MenuKeyEquivalent(":", [.command]))),
                        .item(.standard(.menuCheckDocument, "checkSpelling:", key: MenuKeyEquivalent(";", [.command]))),
                        .separator,
                        .item(.standard(.menuCheckSpellingWhileTyping, "toggleContinuousSpellChecking:", key: nil)),
                        .item(.standard(.menuCheckGrammar, "toggleGrammarChecking:", key: nil)),
                        .item(.standard(.menuCorrectSpelling, "toggleAutomaticSpellingCorrection:", key: nil)),
                    ])),
            .submenu(
                MenuSpec(
                    title: .menuSubstitutions, role: .other,
                    entries: [
                        .item(.standard(.menuShowSubstitutions, "orderFrontSubstitutionsPanel:", key: nil)),
                        .separator,
                        .item(.standard(.menuSmartCopyPaste, "toggleSmartInsertDelete:", key: nil)),
                        .item(.standard(.menuSmartQuotes, "toggleAutomaticQuoteSubstitution:", key: nil)),
                        .item(.standard(.menuSmartDashes, "toggleAutomaticDashSubstitution:", key: nil)),
                        .item(.standard(.menuSmartLinks, "toggleAutomaticLinkDetection:", key: nil)),
                        .item(.standard(.menuTextReplacement, "toggleAutomaticTextReplacement:", key: nil)),
                    ])),
            .submenu(
                MenuSpec(
                    title: .menuSpeech, role: .other,
                    entries: [
                        .item(.standard(.menuStartSpeaking, "startSpeaking:", key: nil)),
                        .item(.standard(.menuStopSpeaking, "stopSpeaking:", key: nil)),
                    ])),
            .item(.standard(.menuEmojiAndSymbols, "orderFrontCharacterPalette:", key: MenuKeyEquivalent(" ", [.command, .control]))),
        ])

    /// View.
    static let view = MenuSpec(
        title: .menuView, role: .view,
        entries: [
            .item(.fabric(.menuShowSidebar, .toggleListPane, MenuKeyEquivalent("s", [.command, .control]), trace: .windowAndNavigation)),
            .item(.fabric(.menuShowDetails, .toggleDetails, MenuKeyEquivalent("i", [.command, .option]), trace: .windowAndNavigation)),
            .separator,
            .item(.fabric(.menuMessagesScope, .showMessagesScope, MenuKeyEquivalent("1", [.command, .control]), trace: .feature("Spaces"))),
        ] + SpaceSlot.allCases.map { space in
            .item(MenuItemSpec(title: .space(space), key: MenuKeyEquivalent(String(space.key), [.command, .control]), action: .fabric(.showSpace, tag: space.rawValue), trace: .feature("Spaces")))
        } + [
            .item(.fabric(.menuUnreadFilter, .showUnread, MenuKeyEquivalent("7", [.command, .control]), trace: .feature("Mark as Unread"))),
            .item(.fabric(.menuPeopleFilter, .showPeople, MenuKeyEquivalent("8", [.command, .control]), trace: .feature("Direct messages, New Message"))),
            .item(.fabric(.menuMentionsFilter, .showMentions, MenuKeyEquivalent("9", [.command, .control]), trace: .feature("Mentions list"))),
            .item(.fabric(.menuAllUnreads, .showAllUnreads, nil, trace: .feature("Mark as Unread"))),
            .accounts,
            .separator,
            .item(.fabric(.menuThreads, .showThreads, nil, trace: .feature("Threads and the thread list"))),
            .separator,
            .item(.fabric(.menuShowJoinsAndLeaves, .toggleJoinsAndLeaves, nil, trace: .feature("System lines for membership changes"))),
            .separator,
            .item(.fabric(.menuBigger, .makeTextBigger, MenuKeyEquivalent("+", [.command]), trace: .feature("Message text size"))),
            .item(.fabric(.menuSmaller, .makeTextSmaller, MenuKeyEquivalent("-", [.command]), trace: .feature("Message text size"))),
            .item(.fabric(.menuActualSize, .makeTextActualSize, nil, trace: .feature("Message text size"))),
            .separator,
            .item(.standard(.menuEnterFullScreen, "toggleFullScreen:", key: MenuKeyEquivalent("f", [.command, .control]))),
        ])

    /// Conversation.
    static let conversation = MenuSpec(
        title: .menuConversation, role: .conversation,
        entries: [
            .item(.fabric(.menuReplyEllipsis, .reply, MenuKeyEquivalent("r", [.command]), trace: .feature("Rich replies of every content kind"))),
            .item(.fabric(.menuReplyInThreadEllipsis, .replyInThread, MenuKeyEquivalent("r", [.command, .shift]), trace: .feature("Threads and the thread list"))),
            .item(.fabric(.menuTapback, .tapback, MenuKeyEquivalent("t", [.command]), trace: .feature("Reactions, and taking one back"))),
            .item(.fabric(.menuEditLastMessage, .editLastMessage, MenuKeyEquivalent("e", [.command]), trace: .feature("Edits and edit history"))),
            .separator,
            .item(.fabric(.menuMarkAsRead, .toggleRead, ReservedShortcuts.sharedWithTheMessageBox, trace: .feature("Mark as Unread"))),
            .item(.fabric(.menuHideAlerts, .toggleAlerts, MenuKeyEquivalent("m", [.command, .option]), trace: .feature("Hide Alerts for any conversation"))),
            .item(.fabric(.menuPin, .togglePin, nil, trace: .feature("Favourites and low priority"))),
            .item(.fabric(.menuMoveToLowPriority, .toggleLowPriority, nil, trace: .feature("Move to Low Priority and back"))),
            .tags,
            .item(.fabric(.menuCopyConversationLink, .copyConversationLink, nil, trace: .feature("Copy Link to Conversation"))),
            .separator,
            .item(.fabric(.menuStartVideoCall, .startVideoCall, nil, trace: .feature("Calls (voice and video)"))),
            .item(.fabric(.menuStartVoiceCall, .startVoiceCall, nil, trace: .feature("Calls (voice and video)"))),
            .item(.fabric(.menuShareMyScreen, .shareMyScreen, nil, trace: .feature("Share My Screen"))),
            .separator,
            .item(.fabric(.menuNextConversation, .nextConversation, MenuKeyEquivalent("\t", [.control]), trace: .windowAndNavigation)),
            .item(.fabric(.menuPreviousConversation, .previousConversation, MenuKeyEquivalent("\t", [.control, .shift]), trace: .windowAndNavigation)),
            .item(
                .fabric(
                    .menuNextUnread, .nextUnreadConversation, MenuKeyEquivalent(MenuKeyEquivalent.downArrow, [.option, .shift]), trace: .windowAndNavigation)),
            .item(
                .fabric(
                    .menuPreviousUnread, .previousUnreadConversation, MenuKeyEquivalent(MenuKeyEquivalent.upArrow, [.option, .shift]),
                    trace: .windowAndNavigation)),
            .submenu(favourites),
            .separator,
            .item(.fabric(.menuJumpToLatest, .jumpToLatest, MenuKeyEquivalent(MenuKeyEquivalent.downArrow, [.command]), trace: .windowAndNavigation)),
            .item(.fabric(.menuJumpToFirstUnread, .jumpToFirstUnread, MenuKeyEquivalent(MenuKeyEquivalent.pageUp, [.shift]), trace: .feature("Read marker"))),
            .item(.fabric(.menuJumpToDate, .jumpToDate, MenuKeyEquivalent("t", [.command, .shift]), trace: .feature("Jump to date"))),
            .separator,
            .item(.fabric(.menuBack, .goBack, MenuKeyEquivalent("[", [.command]), trace: .windowAndNavigation)),
            .item(.fabric(.menuForward, .goForward, MenuKeyEquivalent("]", [.command]), trace: .windowAndNavigation)),
            .separator,
            .item(.fabric(.menuVerify, .verifyPerson, nil, trace: .feature("Encryption, verification, recovery, devices"))),
            .item(.fabric(.menuLeaveConversation, .leaveConversation, nil, trace: .windowAndNavigation)),
            .item(.fabric(.menuForgetConversation, .forgetConversation, nil, trace: .feature("Forget a conversation the account left"))),
            .item(.fabric(.menuRemoveFromList, .removeFromList, nil, trace: .feature("Forget a conversation the account left"))),
        ])

    /// The live Favourites section, with the first conversation after it as the final choice.
    private static let favourites = MenuSpec(
        title: .menuGoToFavourite, role: .favourites,
        entries: PinnedShortcut.allCases.map { pin in
            .item(MenuItemSpec(title: .pinned(pin), key: MenuKeyEquivalent(String(pin.rawValue), [.command]),
                               action: .fabric(.goToPinned, tag: pin.rawValue), trace: .feature("Favourites and low priority")))
        } + [
            .separator,
            .item(.fabric(.menuFirstUnpinned, .goToFirstUnpinned, MenuKeyEquivalent("1", [.command, .option]),
                          trace: .feature("Favourites and low priority"))),
        ])

    /// Format.
    static let format = MenuSpec(
        title: .menuFormat, role: .format,
        entries: [
            .item(.composer(.menuBold, .toggleComposerBold, ComposerFormat.bold.keyEquivalent)),
            .item(.composer(.menuItalic, .toggleComposerItalic, ComposerFormat.italic.keyEquivalent)),
            .item(.composer(.menuUnderline, .toggleComposerUnderline, ComposerFormat.underline.keyEquivalent)),
            .item(.composer(.menuStrikethrough, .toggleComposerStrikethrough, ComposerFormat.strikethrough.keyEquivalent)),
            .item(.composer(.menuAddLink, .insertComposerLink, ComposerFormat.link.keyEquivalent)),
            .item(.composer(.menuInlineCode, .toggleComposerInlineCode, ComposerFormat.inlineCode.keyEquivalent)),
            .separator,
            .item(.composer(.menuQuote, .toggleComposerQuote, ComposerFormat.quote.keyEquivalent)),
            .item(.composer(.menuBulletedList, .toggleComposerBulletedList, ComposerFormat.bulletedList.keyEquivalent)),
            .item(.composer(.menuNumberedList, .toggleComposerNumberedList, ComposerFormat.numberedList.keyEquivalent)),
            .item(.composer(.menuCodeBlock, .toggleComposerCodeBlock, ComposerFormat.codeBlock.keyEquivalent)),
        ])

    /// Window.
    static let window = MenuSpec(
        title: .menuWindow, role: .window,
        entries: [
            .item(.standard(.menuMinimize, "performMiniaturize:", key: MenuKeyEquivalent("m", [.command]))),
            .item(.standard(.menuZoom, "performZoom:", key: nil)),
            .separator,
            .item(.fabric(.menuFabricWindow, .showMainWindow, MenuKeyEquivalent("0", [.command]), trace: .windowAndNavigation)),
            .item(.fabric(.menuCallWindow, .showCallWindow, nil, trace: .feature("Calls (voice and video)"))),
            .item(.fabric(.menuAnswerCall, .answerCall, MenuKeyEquivalent("a", [.command, .control]), trace: .feature("Calls (voice and video)"))),
            .item(.fabric(.menuDeclineCall, .declineCall, MenuKeyEquivalent("x", [.command, .control]), trace: .feature("Calls (voice and video)"))),
            .separator,
            .item(MenuItemSpec(title: .key(.menuBringAllToFront), key: nil, action: .application("arrangeInFront:"), trace: .platform)),
        ])

    /// Help.
    static let help = MenuSpec(
        title: .menuHelp, role: .help,
        entries: [
            .item(.fabric(.menuFabricHelp, .showFabricHelp, nil, trace: .windowAndNavigation)),
            .item(.fabric(.menuKeyboardShortcuts, .showKeyboardShortcuts, nil, trace: .windowAndNavigation)),
            .separator,
            .item(.fabric(.menuExportLogs, .exportLogs, nil, trace: .feature("Health tiers, quit sheet, export logs"))),
            .item(.fabric(.menuReportProblem, .reportProblem, nil, trace: .feature("Health tiers, quit sheet, export logs"))),
            .item(.fabric(.menuContactServerSupport, .contactServerSupport, nil, trace: .feature("Contact Server Support"))),
        ])
}

/// One menu: its title, its role and its entries.
nonisolated package struct MenuSpec: Sendable {
    /// The title's string key.
    package let title: L10nKey
    /// Which menu of the bar it is, for the menus the shell updates itself.
    package let role: MenuRole
    /// The entries in order.
    package let entries: [MenuEntry]
}

/// Which menu a built menu is, so the shell finds the ones it updates (Conversation, Help) and the ones AppKit must know
/// (Window, Help, Services).
nonisolated package enum MenuRole: Sendable, Hashable {
    /// The application menu.
    case application
    /// File.
    case file
    /// Edit.
    case edit
    /// Edit › Find.
    case find
    /// View.
    case view
    /// Conversation.
    case conversation
    /// Conversation › Go to Favourite.
    case favourites
    /// Format.
    case format
    /// Window.
    case window
    /// Help.
    case help
    /// A submenu the shell does not update.
    case other
}

/// One entry of a menu.
nonisolated package indirect enum MenuEntry: Sendable {
    /// An item.
    case item(MenuItemSpec)
    /// A submenu.
    case submenu(MenuSpec)
    /// The system's Services submenu.
    case services
    /// Conversation › Tags ›, whose items W14.4 fills when the submenu opens.
    case tags
    /// The native submenu for switching signed-in accounts.
    case accounts
    /// A separator.
    case separator
}

/// One menu item.
nonisolated package struct MenuItemSpec: Sendable {
    /// Its title.
    package let title: MenuTitle
    /// Its key equivalent, if any.
    package let key: MenuKeyEquivalent?
    /// What it does.
    package let action: MenuItemAction
    /// The feature trace row it draws.
    package let trace: MenuTrace

    /// A standard action sent along the responder chain.
    static func standard(_ title: L10nKey, _ selector: String, key: MenuKeyEquivalent?) -> MenuItemSpec {
        MenuItemSpec(title: .key(title), key: key, action: .responderChain(selector, tag: 0), trace: .platform)
    }

    /// A find command: `performTextFinderAction:` with the finder action as tag.
    static func finder(_ title: L10nKey, _ action: NSTextFinder.Action, _ key: MenuKeyEquivalent?) -> MenuItemSpec {
        MenuItemSpec(title: .key(title), key: key, action: .responderChain("performTextFinderAction:", tag: action.rawValue), trace: .platform)
    }

    /// A Fabric action.
    static func fabric(_ title: L10nKey, _ action: FabricMenuAction, _ key: MenuKeyEquivalent?, trace: MenuTrace) -> MenuItemSpec {
        MenuItemSpec(title: .key(title), key: key, action: .fabric(action, tag: 0), trace: trace)
    }

    /// A composer formatting action, which the focused composer carries through the responder chain.
    static func composer(_ title: L10nKey, _ action: FabricMenuAction, _ key: MenuKeyEquivalent?) -> MenuItemSpec {
        MenuItemSpec(title: .key(title), key: key, action: .fabric(action, tag: 0), trace: .feature("Text, emote, notice messages"))
    }
}

/// A menu item's title.
nonisolated package enum MenuTitle: Sendable {
    /// A string of the strings table.
    case key(L10nKey)
    /// One of the View menu's spaces, until the Filter menu names it.
    case space(SpaceSlot)
    /// Go to Pinned n.
    case pinned(PinnedShortcut)
}

/// What a menu item does.
nonisolated package enum MenuItemAction: Sendable {
    /// A `FabricMenuActions` action, with the tag it reads (a space's or a pin's place).
    case fabric(FabricMenuAction, tag: Int)
    /// A standard action along the responder chain, with the tag it reads.
    case responderChain(String, tag: Int)
    /// The font manager's `addFontTrait:` with a trait as tag.
    case fontTrait(NSFontTraitMask)
    /// An action of the application object.
    case application(String)
}

/// The row of DESIGN.md 1.5 a menu item draws.
nonisolated package enum MenuTrace: Sendable, Hashable {
    /// The row whose feature cell starts with these words.
    case feature(String)
    /// A standard item of the system's menus (the application, text editing, window and spelling items), which draws no
    /// Fabric feature.
    case platform

    /// The menu bar's own row of revision 3's trace (DESIGN.md 1.5: the menu bar in the HIG's order, CR-W14-6), for
    /// the items that draw no other feature (Settings, Show Details, moving between conversations, Back and Forward,
    /// the main and call windows, Help, Leave Conversation).
    static let windowAndNavigation = MenuTrace.feature("The menu bar in the HIG's order")
}

/// The View menu's keys of the Filter menu's spaces.
nonisolated extension SpaceSlot {
    /// The number key, ⌃⌘2 to ⌃⌘6: the place plus one, since ⌃⌘1 is Messages.
    package var key: Int {
        rawValue + 1
    }
}

/// Go to Pinned 1 to 9, ⌘1 to ⌘9.
nonisolated package enum PinnedShortcut: Int, Sendable, Hashable, CaseIterable {
    /// ⌘1.
    case one = 1
    /// ⌘2.
    case two
    /// ⌘3.
    case three
    /// ⌘4.
    case four
    /// ⌘5.
    case five
    /// ⌘6.
    case six
    /// ⌘7.
    case seven
    /// ⌘8.
    case eight
    /// ⌘9.
    case nine
}

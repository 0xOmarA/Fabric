internal import AppKit
internal import FabricStrings

/// The main menu as data (ES 1.8.8): every menu, item, key equivalent and action, in order.
///
/// Fabric's own commands use `performFabricCommand(_:)`; the text system's and the application's commands keep their
/// standard actions (bold and italic are `addFontTrait:` sent to the font manager, the find items are
/// `performTextFinderAction:` with the finder action as tag), so the standard shortcuts reach the standard behaviour;
/// the composer's formatting commands use the composer's own actions.
nonisolated enum MenuLayout {
    /// The top-level menus.
    static let menus: [MenuSpec] = [application, file, edit, format, view, go, room, window, help]

    /// Fabric.
    static let application = MenuSpec(
        title: .menuFabric,
        entries: [
            .item(.standard(.menuAbout, "orderFrontStandardAboutPanel:", key: nil)),
            .separator,
            .item(MenuItemSpec(title: .key(.menuSettings), key: MenuKeyEquivalent(",", [.command]), action: .fabric(.settings))),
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
        title: .menuFile,
        entries: [
            .item(.fabric(.menuNewMessage, .newMessage, MenuKeyEquivalent("n", [.command]))),
            .item(.fabric(.menuNewRoom, .newRoom, MenuKeyEquivalent("n", [.command, .shift]))),
            .item(.fabric(.menuJoinRoom, .joinRoom, MenuKeyEquivalent("j", [.command]))),
            .separator,
            .item(.standard(.menuCloseWindow, "performClose:", key: MenuKeyEquivalent("w", [.command]))),
        ])

    /// Edit.
    static let edit = MenuSpec(
        title: .menuEdit,
        entries: [
            .item(.standard(.menuUndo, "undo:", key: MenuKeyEquivalent("z", [.command]))),
            .item(.standard(.menuRedo, "redo:", key: MenuKeyEquivalent("z", [.command, .shift]))),
            .separator,
            .item(.standard(.menuCut, "cut:", key: MenuKeyEquivalent("x", [.command]))),
            .item(.standard(.menuCopy, "copy:", key: MenuKeyEquivalent("c", [.command]))),
            .item(.standard(.menuPaste, "paste:", key: MenuKeyEquivalent("v", [.command]))),
            .item(.standard(.menuPasteAndMatchStyle, "pasteAsPlainText:", key: MenuKeyEquivalent("v", [.command, .option, .shift]))),
            .item(MenuItemSpec(title: .key(.menuPasteAsMarkdown), key: nil, action: .composer("pasteAsFormattedMarkdown:"))),
            .item(.standard(.menuSelectAll, "selectAll:", key: MenuKeyEquivalent("a", [.command]))),
            .separator,
            .submenu(
                MenuSpec(
                    title: .menuFind,
                    entries: [
                        .item(.finder(.menuFindInRoom, .showFindInterface, MenuKeyEquivalent("f", [.command]))),
                        .item(.finder(.menuFindNext, .nextMatch, MenuKeyEquivalent("g", [.command]))),
                        .item(.finder(.menuFindPrevious, .previousMatch, MenuKeyEquivalent("g", [.command, .shift]))),
                        .item(.finder(.menuUseSelectionForFind, .setSearchString, MenuKeyEquivalent("e", [.command]))),
                    ])),
            .item(.fabric(.menuSearchAllRooms, .searchAllRooms, MenuKeyEquivalent("f", [.command, .shift]))),
            .submenu(
                MenuSpec(
                    title: .menuSpellingAndGrammar,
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
                    title: .menuSubstitutions,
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
                    title: .menuSpeech,
                    entries: [
                        .item(.standard(.menuStartSpeaking, "startSpeaking:", key: nil)),
                        .item(.standard(.menuStopSpeaking, "stopSpeaking:", key: nil)),
                    ])),
        ])

    /// Format.
    static let format = MenuSpec(
        title: .menuFormat,
        entries: [
            .item(MenuItemSpec(title: .key(.menuBold), key: MenuKeyEquivalent("b", [.command]), action: .fontTrait(.boldFontMask))),
            .item(MenuItemSpec(title: .key(.menuItalic), key: MenuKeyEquivalent("i", [.command]), action: .fontTrait(.italicFontMask))),
            .item(.standard(.menuUnderline, "underline:", key: MenuKeyEquivalent("u", [.command]))),
            .item(.composer(.menuStrikethrough, "toggleComposerStrikethrough:", MenuKeyEquivalent("x", [.command, .shift]))),
            .item(.composer(.menuLink, "insertComposerLink:", MenuKeyEquivalent("k", [.command, .shift]))),
            .item(.composer(.menuInlineCode, "toggleComposerInlineCode:", MenuKeyEquivalent("k", [.command, .option]))),
            .separator,
            .item(.composer(.menuQuote, "toggleComposerQuote:", nil)),
            .item(.composer(.menuBulletedList, "toggleComposerBulletedList:", nil)),
            .item(.composer(.menuNumberedList, "toggleComposerNumberedList:", nil)),
            .item(.composer(.menuCodeBlock, "toggleComposerCodeBlock:", nil)),
        ])

    /// View.
    static let view = MenuSpec(
        title: .menuView,
        entries: [
            .item(.fabric(.menuToggleSidebar, .toggleSidebar, MenuKeyEquivalent("s", [.command, .control]))),
            .item(.fabric(.menuToggleInspector, .toggleInspector, MenuKeyEquivalent("0", [.command, .option]))),
            .separator,
            .item(.fabric(.menuThreads, .threads, MenuKeyEquivalent("t", [.command, .shift]))),
            .item(.fabric(.menuMembers, .members, MenuKeyEquivalent("m", [.command, .shift]))),
            .separator,
            .item(.fabric(.menuBigger, .bigger, MenuKeyEquivalent("+", [.command]))),
            .item(.fabric(.menuSmaller, .smaller, MenuKeyEquivalent("-", [.command]))),
            .item(.fabric(.menuActualSize, .actualSize, MenuKeyEquivalent("0", [.command]))),
        ])

    /// Go.
    static let go = MenuSpec(
        title: .menuGo,
        entries: [
            .item(.fabric(.menuQuickSwitcher, .quickSwitcher, MenuKeyEquivalent("k", [.command]))),
            .separator,
            .item(.fabric(.menuBack, .back, MenuKeyEquivalent("[", [.command]))),
            .item(.fabric(.menuForward, .forward, MenuKeyEquivalent("]", [.command]))),
            .separator,
            .item(.fabric(.menuPreviousRoom, .previousRoom, MenuKeyEquivalent(MenuKeyEquivalent.upArrow, [.option]))),
            .item(.fabric(.menuNextRoom, .nextRoom, MenuKeyEquivalent(MenuKeyEquivalent.downArrow, [.option]))),
            .item(.fabric(.menuPreviousUnread, .previousUnread, MenuKeyEquivalent(MenuKeyEquivalent.upArrow, [.option, .shift]))),
            .item(.fabric(.menuNextUnread, .nextUnread, MenuKeyEquivalent(MenuKeyEquivalent.downArrow, [.option, .shift]))),
            .separator,
            .item(.fabric(.menuJumpToLatest, .jumpToLatest, MenuKeyEquivalent(MenuKeyEquivalent.downArrow, [.command]))),
            .item(.fabric(.menuJumpToFirstUnread, .jumpToFirstUnread, MenuKeyEquivalent(MenuKeyEquivalent.pageUp, [.shift]))),
            .separator,
        ] + SpaceSlot.allCases.map { slot in
            .item(MenuItemSpec(title: .space(slot), key: MenuKeyEquivalent(String(slot.rawValue), [.command]), action: .fabric(.space(slot))))
        })

    /// Room.
    static let room = MenuSpec(
        title: .menuRoom,
        entries: [
            .item(.fabric(.menuReply, .reply, MenuKeyEquivalent("r", [.command]))),
            .item(.fabric(.menuReplyInThread, .replyInThread, MenuKeyEquivalent("r", [.command, .shift]))),
            .item(.fabric(.menuReact, .react, MenuKeyEquivalent("r", [.command, .option]))),
            .separator,
            .item(.fabric(.menuMarkAsRead, .markAsRead, MenuKeyEquivalent("u", [.command, .shift]))),
            .item(.fabric(.menuRoomInfo, .roomInfo, MenuKeyEquivalent("i", [.command, .option]))),
            .separator,
            .item(.fabric(.menuStartVoiceCall, .startVoiceCall, nil)),
            .item(.fabric(.menuStartVideoCall, .startVideoCall, nil)),
            .separator,
            .item(.fabric(.menuLeaveRoom, .leaveRoom, nil)),
        ])

    /// Window.
    static let window = MenuSpec(
        title: .menuWindow,
        entries: [
            .item(.standard(.menuMinimize, "performMiniaturize:", key: MenuKeyEquivalent("m", [.command]))),
            .item(.standard(.menuZoom, "performZoom:", key: nil)),
            .separator,
            .item(.fabric(.menuMainWindow, .showMainWindow, nil)),
            .item(.fabric(.menuCallWindow, .showCallWindow, nil)),
            .separator,
            .item(MenuItemSpec(title: .key(.menuBringAllToFront), key: nil, action: .application("arrangeInFront:"))),
        ])

    /// Help.
    static let help = MenuSpec(
        title: .menuHelp,
        entries: [
            .item(.fabric(.menuFabricHelp, .help, nil)),
            .separator,
            .item(.fabric(.menuExportLogs, .exportLogs, nil)),
            .item(.fabric(.menuReportProblem, .reportProblem, nil)),
        ])
}

/// One menu: its title and entries.
nonisolated struct MenuSpec: Sendable {
    /// The title's string key.
    let title: L10nKey
    /// The entries in order.
    let entries: [MenuEntry]
}

/// One entry of a menu.
nonisolated indirect enum MenuEntry: Sendable {
    /// An item.
    case item(MenuItemSpec)
    /// A submenu.
    case submenu(MenuSpec)
    /// The system's Services submenu.
    case services
    /// A separator.
    case separator
}

/// One menu item.
nonisolated struct MenuItemSpec: Sendable {
    /// Its title.
    let title: MenuTitle
    /// Its key equivalent, if any.
    let key: MenuKeyEquivalent?
    /// What it does.
    let action: MenuItemAction

    /// A standard action sent along the responder chain.
    static func standard(_ title: L10nKey, _ selector: String, key: MenuKeyEquivalent?) -> MenuItemSpec {
        MenuItemSpec(title: .key(title), key: key, action: .responderChain(selector, tag: 0))
    }

    /// A find command: `performTextFinderAction:` with the finder action as tag.
    static func finder(_ title: L10nKey, _ action: NSTextFinder.Action, _ key: MenuKeyEquivalent) -> MenuItemSpec {
        MenuItemSpec(title: .key(title), key: key, action: .responderChain("performTextFinderAction:", tag: action.rawValue))
    }

    /// A Fabric command.
    static func fabric(_ title: L10nKey, _ command: MenuCommand, _ key: MenuKeyEquivalent?) -> MenuItemSpec {
        MenuItemSpec(title: .key(title), key: key, action: .fabric(command))
    }

    /// A composer formatting action.
    static func composer(_ title: L10nKey, _ selector: String, _ key: MenuKeyEquivalent?) -> MenuItemSpec {
        MenuItemSpec(title: .key(title), key: key, action: .composer(selector))
    }
}

/// A menu item's title.
nonisolated enum MenuTitle: Sendable {
    /// A string of the strings table.
    case key(L10nKey)
    /// "Space n".
    case space(SpaceSlot)
}

/// What a menu item does.
nonisolated enum MenuItemAction: Sendable {
    /// A Fabric command, through `performFabricCommand(_:)`.
    case fabric(MenuCommand)
    /// A standard action along the responder chain, with the tag it reads.
    case responderChain(String, tag: Int)
    /// A composer action along the responder chain (the composer implements it while it has focus).
    case composer(String)
    /// The font manager's `addFontTrait:` with a trait as tag.
    case fontTrait(NSFontTraitMask)
    /// An action of the application object.
    case application(String)
}

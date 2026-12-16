package import FabricStrings

/// The menu bar lists the same commands that dispatch, Help and Settings use, in menu order.
/// Only Check for Updates and the Keyboard Shortcuts alias have no binding of their own.
nonisolated enum MenuLayout {
    /// The top-level menus.
    static let menus: [MenuSpec] = [application, file, edit, view, conversation, format, window, help]

    static let application = MenuSpec(
        title: .menuFabric, role: .application,
        entries: [
            .command(WindowShortcuts.about),
            .action(.menuCheckForUpdates, .responderChain("checkForUpdates:", tag: 0)),
            .separator,
            .command(WindowShortcuts.settings),
            .separator,
            .services,
            .separator,
            .command(WindowShortcuts.hideFabric),
            .command(WindowShortcuts.hideOthers),
            .command(WindowShortcuts.showAll),
            .separator,
            .command(WindowShortcuts.quit),
        ])

    static let file = MenuSpec(
        title: .menuFile, role: .file,
        entries: [
            .command(WindowShortcuts.newMessage),
            .command(WindowShortcuts.newGroupOrRoom),
            .command(WindowShortcuts.createSpace),
            .command(WindowShortcuts.browsePublicRooms),
            .command(WindowShortcuts.openLink),
            .separator,
            .command(WindowShortcuts.closeWindow),
        ])

    static let edit = MenuSpec(
        title: .menuEdit, role: .edit,
        entries: [
            .command(WindowShortcuts.undo),
            .command(WindowShortcuts.redo),
            .separator,
            .command(WindowShortcuts.cut),
            .command(WindowShortcuts.copy),
            .command(WindowShortcuts.paste),
            .command(WindowShortcuts.pasteAndMatchStyle),
            .command(WindowShortcuts.pasteAsMarkdown),
            .command(WindowShortcuts.delete),
            .command(WindowShortcuts.selectAll),
            .separator,
            .submenu(
                MenuSpec(
                    title: .menuFind, role: .find,
                    entries: [
                        .command(SearchCallFileShortcuts.search),
                        .command(SearchCallFileShortcuts.findInConversation),
                        .command(SearchCallFileShortcuts.findNext),
                        .command(SearchCallFileShortcuts.findPrevious),
                        .command(SearchCallFileShortcuts.useSelectionForFind),
                    ])),
            .submenu(
                MenuSpec(
                    title: .menuSpellingAndGrammar, role: .other,
                    entries: [
                        .command(WindowShortcuts.showSpelling),
                        .command(WindowShortcuts.checkDocument),
                        .separator,
                        .command(WindowShortcuts.checkSpellingWhileTyping),
                        .command(WindowShortcuts.checkGrammar),
                        .command(WindowShortcuts.correctSpelling),
                    ])),
            .submenu(
                MenuSpec(
                    title: .menuSubstitutions, role: .other,
                    entries: [
                        .command(WindowShortcuts.showSubstitutions),
                        .separator,
                        .command(WindowShortcuts.smartCopyPaste),
                        .command(WindowShortcuts.smartQuotes),
                        .command(WindowShortcuts.smartDashes),
                        .command(WindowShortcuts.smartLinks),
                        .command(WindowShortcuts.textReplacement),
                    ])),
            .submenu(
                MenuSpec(
                    title: .menuSpeech, role: .other,
                    entries: [
                        .command(WindowShortcuts.startSpeaking),
                        .command(WindowShortcuts.stopSpeaking),
                    ])),
            .command(WindowShortcuts.emojiAndSymbols),
        ])

    static let view = MenuSpec(
        title: .menuView, role: .view,
        entries: [
            .command(WindowShortcuts.showSidebar),
            .command(WindowShortcuts.showDetails),
            .separator,
            .command(WindowShortcuts.messagesScope),
        ] + SpaceSlot.allCases.map { space in
            .command(WindowShortcuts.space(space))
        } + [
            .command(WindowShortcuts.unreadFilter),
            .command(WindowShortcuts.peopleFilter),
            .command(WindowShortcuts.activityInbox),
            .command(NavigationShortcuts.allUnreads),
            .accounts,
            .separator,
            .command(WindowShortcuts.threads),
            .separator,
            .command(WindowShortcuts.showJoinsAndLeaves),
            .separator,
            .command(WindowShortcuts.bigger),
            .command(WindowShortcuts.smaller),
            .command(WindowShortcuts.actualSize),
            .separator,
            .command(WindowShortcuts.enterFullScreen),
        ])

    static let conversation = MenuSpec(
        title: .menuConversation, role: .conversation,
        entries: [
            .command(WindowShortcuts.replyEllipsis),
            .command(WindowShortcuts.replyInThreadEllipsis),
            .command(WindowShortcuts.tapback),
            .command(ComposerShortcuts.editLast),
            .separator,
            .command(WindowShortcuts.markAsRead),
            .command(WindowShortcuts.hideAlerts),
            .command(WindowShortcuts.pin),
            .command(WindowShortcuts.moveToLowPriority),
            .tags,
            .command(WindowShortcuts.copyConversationLink),
            .separator,
            .command(WindowShortcuts.startVideoCall),
            .command(WindowShortcuts.startVoiceCall),
            .command(WindowShortcuts.shareMyScreen),
            .separator,
            .command(WindowShortcuts.nextConversation),
            .command(WindowShortcuts.previousConversation),
            .command(WindowShortcuts.nextUnread),
            .command(WindowShortcuts.previousUnread),
            .submenu(favourites),
            .separator,
            .command(WindowShortcuts.jumpToLatest),
            .command(MessageShortcuts.jumpToFirstUnread),
            .command(WindowShortcuts.jumpToDate),
            .separator,
            .command(WindowShortcuts.back),
            .command(WindowShortcuts.forward),
            .separator,
            .command(WindowShortcuts.verify),
            .command(WindowShortcuts.leaveConversation),
            .command(WindowShortcuts.forgetConversation),
            .command(WindowShortcuts.removeFromList),
        ])

    /// The live Favourites section, with the first conversation after it as the final choice.
    private static let favourites = MenuSpec(
        title: .menuGoToFavourite, role: .favourites,
        entries: PinnedShortcut.allCases.map { .command(WindowShortcuts.pinned($0)) } + [
            .separator,
            .command(WindowShortcuts.firstUnpinned),
        ])

    static let format = MenuSpec(
        title: .menuFormat, role: .format,
        entries: [
            .command(ComposerShortcuts.command(for: .bold)),
            .command(ComposerShortcuts.command(for: .italic)),
            .command(ComposerShortcuts.command(for: .underline)),
            .command(ComposerShortcuts.command(for: .strikethrough)),
            .command(ComposerShortcuts.command(for: .link)),
            .command(ComposerShortcuts.command(for: .inlineCode)),
            .separator,
            .command(ComposerShortcuts.command(for: .quote)),
            .command(ComposerShortcuts.command(for: .bulletedList)),
            .command(ComposerShortcuts.command(for: .numberedList)),
            .command(ComposerShortcuts.command(for: .codeBlock)),
        ])

    static let window = MenuSpec(
        title: .menuWindow, role: .window,
        entries: [
            .command(WindowShortcuts.minimize),
            .command(WindowShortcuts.zoom),
            .separator,
            .command(WindowShortcuts.fabricWindow),
            .command(WindowShortcuts.callWindow),
            .command(WindowShortcuts.answerCall),
            .command(WindowShortcuts.declineCall),
            .separator,
            .command(WindowShortcuts.bringAllToFront),
        ])

    static let help = MenuSpec(
        title: .menuHelp, role: .help,
        entries: [
            .command(WindowShortcuts.fabricHelp),
            .action(.menuKeyboardShortcuts, .fabric(.showKeyboardShortcuts, tag: 0)),
            .separator,
            .command(WindowShortcuts.exportLogs),
            .command(WindowShortcuts.reportProblem),
            .command(WindowShortcuts.contactServerSupport),
        ])
}

/// One menu: its title, its role and its entries.
nonisolated struct MenuSpec: Sendable {
    /// The title's string key.
    let title: L10n
    /// Which menu of the bar it is, for the menus the shell updates itself.
    let role: MenuRole
    /// The entries in order.
    let entries: [MenuEntry]
}

/// Which menu a built menu is, so the shell finds the ones it updates (Conversation, Help) and the ones AppKit must know
/// (Window, Help, Services).
nonisolated package enum MenuRole: Sendable, Hashable {
    case application
    case file
    case edit
    /// Edit › Find.
    case find
    case view
    case conversation
    /// Conversation › Go to Favourite.
    case favourites
    case format
    case window
    case help
    /// A submenu the shell does not update.
    case other
}

/// One entry of a menu.
nonisolated enum MenuEntry: Sendable {
    case command(ShortcutCommand)
    case action(L10n, MenuItemAction)
    case submenu(MenuSpec)
    /// The system's Services submenu.
    case services
    /// Conversation › Tags ›, whose items W14.4 fills when the submenu opens.
    case tags
    /// The native submenu for switching signed-in accounts.
    case accounts
    case separator
}

/// A menu item's title.
nonisolated package enum MenuTitle: Sendable {
    /// A string of the strings table.
    case key(L10n)
    /// One of the View menu's spaces, until the Filter menu names it.
    case space(SpaceSlot)
    /// Go to Pinned n.
    case pinned(PinnedShortcut)

    func label(resolver: L10nResolver) -> String {
        switch self {
        case .key(let key): key(resolver: resolver)
        case .space(let slot): L10n.menuSpace(number: slot.rawValue, resolver: resolver)
        case .pinned(let place): L10n.menuGoToPinned(number: place.rawValue, resolver: resolver)
        }
    }
}

nonisolated package enum MenuItemAction: Sendable {
    /// A `FabricMenuActions` action, with the tag it reads (a space's or a pin's place).
    case fabric(FabricMenuAction, tag: Int)
    /// A standard action along the responder chain, with the tag it reads.
    case responderChain(String, tag: Int)
    /// An action registered by its owning window.
    case shortcut
    case application(String)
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

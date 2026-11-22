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
            .item(WindowShortcuts.about.menuItem),
            .separator,
            .item(WindowShortcuts.settings.menuItem),
            .separator,
            .services,
            .separator,
            .item(WindowShortcuts.hideFabric.menuItem),
            .item(WindowShortcuts.hideOthers.menuItem),
            .item(WindowShortcuts.showAll.menuItem),
            .separator,
            .item(WindowShortcuts.quit.menuItem),
        ])

    /// File.
    static let file = MenuSpec(
        title: .menuFile, role: .file,
        entries: [
            .item(WindowShortcuts.newMessage.menuItem),
            .item(WindowShortcuts.newGroupOrRoom.menuItem),
            .item(WindowShortcuts.createSpace.menuItem),
            .item(WindowShortcuts.browsePublicRooms.menuItem),
            .item(WindowShortcuts.openLink.menuItem),
            .separator,
            .item(WindowShortcuts.closeWindow.menuItem),
        ])

    /// Edit.
    static let edit = MenuSpec(
        title: .menuEdit, role: .edit,
        entries: [
            .item(WindowShortcuts.undo.menuItem),
            .item(WindowShortcuts.redo.menuItem),
            .separator,
            .item(WindowShortcuts.cut.menuItem),
            .item(WindowShortcuts.copy.menuItem),
            .item(WindowShortcuts.paste.menuItem),
            .item(WindowShortcuts.pasteAndMatchStyle.menuItem),
            .item(WindowShortcuts.pasteAsMarkdown.menuItem),
            .item(WindowShortcuts.delete.menuItem),
            .item(WindowShortcuts.selectAll.menuItem),
            .separator,
            .submenu(
                MenuSpec(
                    title: .menuFind, role: .find,
                    entries: [
                        .item(SearchCallFileShortcuts.search.menuItem),
                        .item(
                            SearchCallFileShortcuts.findInConversation.menuItem),
                        .item(SearchCallFileShortcuts.findNext.menuItem),
                        .item(SearchCallFileShortcuts.findPrevious.menuItem),
                        .item(SearchCallFileShortcuts.useSelectionForFind.menuItem),
                    ])),
            .submenu(
                MenuSpec(
                    title: .menuSpellingAndGrammar, role: .other,
                    entries: [
                        .item(WindowShortcuts.showSpelling.menuItem),
                        .item(WindowShortcuts.checkDocument.menuItem),
                        .separator,
                        .item(WindowShortcuts.checkSpellingWhileTyping.menuItem),
                        .item(WindowShortcuts.checkGrammar.menuItem),
                        .item(WindowShortcuts.correctSpelling.menuItem),
                    ])),
            .submenu(
                MenuSpec(
                    title: .menuSubstitutions, role: .other,
                    entries: [
                        .item(WindowShortcuts.showSubstitutions.menuItem),
                        .separator,
                        .item(WindowShortcuts.smartCopyPaste.menuItem),
                        .item(WindowShortcuts.smartQuotes.menuItem),
                        .item(WindowShortcuts.smartDashes.menuItem),
                        .item(WindowShortcuts.smartLinks.menuItem),
                        .item(WindowShortcuts.textReplacement.menuItem),
                    ])),
            .submenu(
                MenuSpec(
                    title: .menuSpeech, role: .other,
                    entries: [
                        .item(WindowShortcuts.startSpeaking.menuItem),
                        .item(WindowShortcuts.stopSpeaking.menuItem),
                    ])),
            .item(WindowShortcuts.emojiAndSymbols.menuItem),
        ])

    /// View.
    static let view = MenuSpec(
        title: .menuView, role: .view,
        entries: [
            .item(WindowShortcuts.showSidebar.menuItem),
            .item(WindowShortcuts.showDetails.menuItem),
            .separator,
            .item(WindowShortcuts.messagesScope.menuItem),
        ] + SpaceSlot.allCases.map { space in
            .item(WindowShortcuts.space(space).menuItem)
        } + [
            .item(WindowShortcuts.unreadFilter.menuItem),
            .item(WindowShortcuts.peopleFilter.menuItem),
            .item(WindowShortcuts.mentionsFilter.menuItem),
            .item(.fabric(.menuAllUnreads, .showAllUnreads, nil, trace: .feature("Mark as Unread"))),
            .accounts,
            .separator,
            .item(WindowShortcuts.threads.menuItem),
            .separator,
            .item(WindowShortcuts.showJoinsAndLeaves.menuItem),
            .separator,
            .item(WindowShortcuts.bigger.menuItem),
            .item(WindowShortcuts.smaller.menuItem),
            .item(WindowShortcuts.actualSize.menuItem),
            .separator,
            .item(WindowShortcuts.enterFullScreen.menuItem),
        ])

    /// Conversation.
    static let conversation = MenuSpec(
        title: .menuConversation, role: .conversation,
        entries: [
            .item(WindowShortcuts.replyEllipsis.menuItem),
            .item(WindowShortcuts.replyInThreadEllipsis.menuItem),
            .item(WindowShortcuts.tapback.menuItem),
            .item(ComposerShortcuts.editLast.menuItem),
            .separator,
            .item(WindowShortcuts.markAsRead.menuItem),
            .item(WindowShortcuts.hideAlerts.menuItem),
            .item(WindowShortcuts.pin.menuItem),
            .item(WindowShortcuts.moveToLowPriority.menuItem),
            .tags,
            .item(WindowShortcuts.copyConversationLink.menuItem),
            .separator,
            .item(WindowShortcuts.startVideoCall.menuItem),
            .item(WindowShortcuts.startVoiceCall.menuItem),
            .item(WindowShortcuts.shareMyScreen.menuItem),
            .separator,
            .item(WindowShortcuts.nextConversation.menuItem),
            .item(WindowShortcuts.previousConversation.menuItem),
            .item(
                WindowShortcuts.nextUnread.menuItem),
            .item(
                WindowShortcuts.previousUnread.menuItem),
        ] + PinnedShortcut.allCases.map { pin in
            .item(WindowShortcuts.pinned(pin).menuItem)
        } + [
            .item(WindowShortcuts.firstUnpinned.menuItem),
            .submenu(favourites),
            .separator,
            .item(WindowShortcuts.jumpToLatest.menuItem),
            .item(MessageShortcuts.jumpToFirstUnread.menuItem),
            .item(WindowShortcuts.jumpToDate.menuItem),
            .separator,
            .item(WindowShortcuts.back.menuItem),
            .item(WindowShortcuts.forward.menuItem),
            .separator,
            .item(WindowShortcuts.verify.menuItem),
            .item(WindowShortcuts.leaveConversation.menuItem),
            .item(WindowShortcuts.forgetConversation.menuItem),
            .item(WindowShortcuts.removeFromList.menuItem),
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
            .item(ComposerShortcuts.command(for: .bold).menuItem),
            .item(ComposerShortcuts.command(for: .italic).menuItem),
            .item(ComposerShortcuts.command(for: .underline).menuItem),
            .item(ComposerShortcuts.command(for: .strikethrough).menuItem),
            .item(ComposerShortcuts.command(for: .link).menuItem),
            .item(ComposerShortcuts.command(for: .inlineCode).menuItem),
            .separator,
            .item(ComposerShortcuts.command(for: .quote).menuItem),
            .item(ComposerShortcuts.command(for: .bulletedList).menuItem),
            .item(ComposerShortcuts.command(for: .numberedList).menuItem),
            .item(ComposerShortcuts.command(for: .codeBlock).menuItem),
        ])

    /// Window.
    static let window = MenuSpec(
        title: .menuWindow, role: .window,
        entries: [
            .item(WindowShortcuts.minimize.menuItem),
            .item(WindowShortcuts.zoom.menuItem),
            .separator,
            .item(WindowShortcuts.fabricWindow.menuItem),
            .item(WindowShortcuts.callWindow.menuItem),
            .item(WindowShortcuts.answerCall.menuItem),
            .item(WindowShortcuts.declineCall.menuItem),
            .separator,
            .item(WindowShortcuts.bringAllToFront.menuItem),
        ])

    /// Help.
    static let help = MenuSpec(
        title: .menuHelp, role: .help,
        entries: [
            .item(WindowShortcuts.fabricHelp.menuItem),
            .item(.fabric(.menuKeyboardShortcuts, .showKeyboardShortcuts, nil, trace: .windowAndNavigation)),
            .separator,
            .item(WindowShortcuts.exportLogs.menuItem),
            .item(WindowShortcuts.reportProblem.menuItem),
            .item(WindowShortcuts.contactServerSupport.menuItem),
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

    /// The command identity used to update the item's current keys.
    package let shortcutID: String?

    /// A menu item produced by a command or a keyless platform item.
    package init(title: MenuTitle, key: MenuKeyEquivalent?, action: MenuItemAction, trace: MenuTrace, shortcutID: String? = nil) {
        self.title = title
        self.key = key
        self.action = action
        self.trace = trace
        self.shortcutID = shortcutID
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
    /// An action registered by its owning window.
    case shortcut(String)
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

package import AppKit
package import FabricPresentation
internal import FabricComponents
internal import FabricStrings

/// The message menu (DESIGN.md C65, Slack's message menu): the row's actions in groups in Slack's order and Slack's
/// sentence case, each with Slack's glyph where Slack draws one and Slack's single-key shortcut, "Delete message…" last
/// in `destructive` rose with no glyph, as Slack's. Slack's secondary-click groups where Fabric shares them: Add
/// reaction…, Reply in thread, Reply and Forward message… first; Edit message; Mark unread; Copy link and Copy message;
/// Pin to room; View source in the place of Slack's Connect to apps; Delete message… alone at the bottom. It is what More in the hover bar, a secondary click on
/// a row and the thread card's ⋯ open, drawn as Slack's menu card (`MenuCard`). Actions the row does not offer are
/// absent. Its last section, the message's delivery and who has seen it, is `MessageMenuReceipts`'.
nonisolated package enum MessageMenu {
    /// One item of the menu.
    package struct Entry: Sendable, Equatable {
        /// The action.
        package let action: TimelineRowAction
        /// The title.
        package let title: String
        /// The leading symbol.
        package let symbol: SymbolName
        /// The key equivalent and its modifiers, shown trailing.
        package let key: String
        /// The key equivalent's modifiers.
        package let modifiers: NSEvent.ModifierFlags
        /// Whether the item is destructive.
        package let destructive: Bool

        /// Builds the item with the assignment in effect when the menu opens.
        @MainActor
        init(action: TimelineRowAction, title: String, symbol: SymbolName, destructive: Bool = false) {
            let equivalent = MessageShortcuts.command(for: action).flatMap { ShortcutBindings.shared.keys(for: $0).first }
            self.action = action
            self.title = title
            self.symbol = symbol
            key = equivalent?.key ?? ""
            modifiers = equivalent?.modifiers.mask ?? []
            self.destructive = destructive
        }
    }

    /// The groups of `actions`, in the menu's order, Slack's message menu's with Fabric's own items at the end of their
    /// group; empty groups are left out.
    @MainActor
    package static func groups(of actions: [TimelineRowAction]) -> [[Entry]] {
        let order: [[TimelineRowAction]] = [
            [.showMessage, .openEncryptionSettings], [.react, .replyInThread, .forward, .viewReactions, .reply], [.edit], [.openInMaps, .saveToFile], [.markUnreadFromHere], [.copyLink, .copy], [.pin, .unpin], [.pollDetails, .endPoll],
            [.viewSource], [.report], [.cancelUpload], [.delete, .deleteUnsent],
        ]
        return order.map { group in group.filter(actions.contains).map(entry) }.filter { !$0.isEmpty }
    }

    /// The menu entry and the primary assignment currently in effect for its command.
    @MainActor
    static func entry(_ action: TimelineRowAction) -> Entry {
        switch action {
        case .react: Entry(action: action, title: L10n.actionsMenuAddReaction(), symbol: .fabricFaceSmilingBadgePlus)
        case .viewReactions: Entry(action: action, title: L10n.messageMenuViewReactions(), symbol: .fabricFaceSmiling)
        case .reply: Entry(action: action, title: L10n.actionReply(), symbol: .arrowshapeTurnUpLeft)
        case .replyInThread: Entry(action: action, title: L10n.messageMenuReplyInThread(), symbol: .textBubble)
        case .edit: Entry(action: action, title: L10n.actionsMenuEditMessage(), symbol: .pencil)
        case .copy: Entry(action: action, title: L10n.messageMenuCopy(), symbol: .docOnDoc)
        case .copyLink: Entry(action: action, title: L10n.messageMenuCopyLink(), symbol: .link)
        case .forward: Entry(action: action, title: L10n.messageMenuForward(), symbol: .arrowshapeTurnUpRight)
        case .pin: Entry(action: action, title: L10n.messageMenuPin(), symbol: .pin)
        case .unpin: Entry(action: action, title: L10n.messageMenuUnpin(), symbol: .pinSlash)
        case .markUnreadFromHere:
            Entry(action: action, title: L10n.messageMenuMarkUnread(), symbol: .messageBadge)
        case .viewSource:
            Entry(action: action, title: L10n.messageMenuViewSource(), symbol: .chevronLeftForwardslashChevronRight)
        case .delete: Entry(action: action, title: L10n.messageMenuDelete(), symbol: .trash, destructive: true)
        case .report: Entry(action: action, title: L10n.messageMenuReport(), symbol: .flag)
        case .loadMissing: Entry(action: action, title: L10n.timelineFixTryAgain(), symbol: .arrowDown)
        case .showMessage: Entry(action: action, title: L10n.messageMenuShowMessage(), symbol: .eye)
        case .openEncryptionSettings:
            Entry(action: action, title: L10n.messageMenuEncryptionSettings(), symbol: .checkmarkShield)
        case .cancelUpload: Entry(action: action, title: L10n.messageMenuCancelUpload(), symbol: .xmark, destructive: true)
        case .saveToFile: Entry(action: action, title: L10n.messageMenuSaveToFile(), symbol: .squareAndArrowDown)
        case .openInMaps: Entry(action: action, title: L10n.actionOpenInMaps(), symbol: .locationFill)
        case .endPoll: Entry(action: action, title: L10n.messageMenuEndPoll(), symbol: .chartBarXaxis)
        case .pollDetails: Entry(action: action, title: L10n.messageMenuPollDetails(), symbol: .chartBarXaxis)
        case .open:
            // Opening is a double click or Space on the row, as in Slack, never a menu item; VoiceOver offers it.
            Entry(action: action, title: L10n.actionOpen(), symbol: .eye)
        case .deleteUnsent:
            // A message still waiting to be sent: it goes from the queue at once, and nothing reaches the server.
            Entry(action: action, title: L10n.messageMenuDeleteUnsent(), symbol: .trash, destructive: true)
        case .restoreFromRecoveryKey, .importKeys, .setUpRecovery, .verifyThisMac:
            // An unreadable message's fixes stand on its line and in Why?, never in the message menu.
            Entry(action: action, title: action.title, symbol: .checkmarkShield)
        case .explainUnreadable:
            // Why? opens over the row's own link, never from the menu.
            Entry(action: action, title: action.title, symbol: .xmarkShield)
        case .tryAgain, .sendNow, .sendUnencrypted, .sendAsFile, .chooseSmallerFile, .learnMore, .contactAdministrator, .contactServerSupport, .reviewDevices, .sendAnyway, .dismissNotice:
            // An unsent message's fixes sit in its own fix menu, never in the message menu's groups.
            Entry(action: action, title: action.title, symbol: .exclamationmarkCircle)
        }
    }

    /// Puts `follow`, the replies' notifications, where Slack's message menu has it: after Mark unread in its group, else
    /// in a group of its own after Edit message, else first.
    @MainActor
    package static func insertReplies(_ follow: NSMenuItem, in menu: NSMenu) {
        if let unread = menu.items.firstIndex(where: { $0.title == entry(.markUnreadFromHere).title }) {
            menu.insertItem(follow, at: unread + 1)
        } else if menu.items.first?.title == entry(.edit).title {
            menu.insertItem(follow, at: 1)
            menu.insertItem(.separator(), at: 1)
        } else {
            if !menu.items.isEmpty {
                menu.insertItem(.separator(), at: 0)
            }
            menu.insertItem(follow, at: 0)
        }
    }

    /// The menu of `actions`, each item sending `selector` to `target` with its action boxed as the represented object.
    @MainActor
    package static func menu(of actions: [TimelineRowAction], target: AnyObject, selector: Selector, box: (TimelineRowAction) -> Any) -> NSMenu? {
        let groups = groups(of: actions)
        guard !groups.isEmpty else {
            return nil
        }
        let menu = NSMenu()
        for (index, group) in groups.enumerated() {
            if index > 0 {
                menu.addItem(.separator())
            }
            for entry in group {
                menu.addItem(item(of: entry, target: target, selector: selector, box: box))
            }
        }
        return menu
    }

    /// The item of `entry`, sending `selector` to `target` with its action boxed as the represented object; a
    /// destructive one drawn in red.
    @MainActor
    static func item(of entry: Entry, target: AnyObject?, selector: Selector, box: (TimelineRowAction) -> Any) -> NSMenuItem {
        let item = styledItem(title: entry.title, symbol: entry.symbol, action: selector, key: entry.key)
        if let glyph = slackGlyph(of: entry.action) {
            item.image = MenuCard.glyphImage(glyph.image(side: glyphSide))
        } else if [.delete, .deleteUnsent].contains(entry.action) {
            item.image = nil
        }
        item.keyEquivalentModifierMask = entry.modifiers
        item.target = target
        item.representedObject = box(entry.action)
        if entry.destructive {
            item.identifier = MenuCard.destructive
            item.attributedTitle = NSAttributedString(string: entry.title, attributes: [.foregroundColor: FabricColor.color(.destructive), .font: font])
        }
        return item
    }

    /// The side of Slack's message menu glyphs.
    package static let glyphSide: CGFloat = 18

    /// Slack's glyph for `action`'s row where Slack's message menu has the same row; nil keeps Fabric's symbol.
    static func slackGlyph(of action: TimelineRowAction) -> SlackComposerGlyph? {
        switch action {
        case .edit: .edit
        case .markUnreadFromHere: .markAsUnread
        case .copyLink: .link
        case .copy: .copyText
        case .pin, .unpin: .messagePin
        case .react: .addReaction
        case .replyInThread: .threads
        case .forward: .shareMessage
        default: nil
        }
    }

    /// The actions a menu that offered `opened` gains once the room's rules are read and its row offers `now`: those
    /// `now` adds, in the menu's order. Nothing when the rules refuse what they gate, or allow nothing new.
    @MainActor
    package static func gained(opened: [TimelineRowAction], now: [TimelineRowAction]) -> [Entry] {
        groups(of: now.filter { !opened.contains($0) }).flatMap(\.self)
    }

    /// The menu's title font, which its rows drawn with attributes use.
    @MainActor
    static var font: NSFont {
        FabricFont.font(size: 13.5, weight: .regular, design: .standard)
    }

    /// The font of a row's quiet trailing words (the Seen by list's times, its "and 4 more").
    @MainActor
    static var hintFont: NSFont {
        FabricFont.font(size: 13, weight: .regular, design: .standard)
    }

    /// A row of the menu as its other rows are drawn: `title` with its 13.5 pt `symbol` shown, sending `action`.
    @MainActor
    static func styledItem(title: String, symbol: SymbolName, action: Selector? = nil, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.image = FabricSymbol.image(SymbolUse(symbol, 13.5))
        if #available(macOS 27.0, *) {
            item.preferredImageVisibility = .visible
        }
        return item
    }
}

/// An open message menu that gains what the room's rules allow once they are read (DESIGN.md C65). Delete, Pin and
/// Unpin, and Delete on another person's message for a moderator, show only once the room's rules are known (a removal
/// cannot be taken back, R078), and the rules are a read of their own that may land after the menu opened. The menu
/// never waits to open: one opened before the read lacks those items, and when the rules arrive it adds what they allow
/// as its last group, after everything it shows, so nothing in it moves. A menu opened with the rules read gains
/// nothing, and neither does one whose rules refuse. What the rules take away stays until the menu closes; choosing
/// it goes to the server, which decides, as every action does.
///
/// ```swift
/// let growth = MessageMenuGrowth(item: id, menu: menu, offered: actions, rulesRead: context.room.rulesRead, target: self, selector: #selector(act(_:))) { $0 }
/// growth.rulesArrived(offering: TimelineRowAction.available(for: item, in: newContext))   // the timeline, as the rules land
/// ```
@MainActor
package final class MessageMenuGrowth {
    /// The row the menu belongs to.
    package let item: TimelineRowID
    /// The menu shown.
    package let menu: NSMenu
    /// What the menu offers now.
    package private(set) var offered: [TimelineRowAction]
    /// Whether the room's rules were known when the menu offered what it offers.
    package private(set) var rulesRead: Bool
    /// Where the menu's items send their action.
    private weak var target: AnyObject?
    /// The action's selector.
    private let selector: Selector
    /// The represented object of an action's item.
    private let box: (TimelineRowAction) -> Any

    /// The growth of `menu`, the menu of `item` offering `offered`, opened with the room's rules read or not; items it
    /// gains send `selector` to `target` with `box`'s object, as the menu's own items do.
    package init(
        item: TimelineRowID, menu: NSMenu, offered: [TimelineRowAction], rulesRead: Bool, target: AnyObject?, selector: Selector,
        box: @escaping (TimelineRowAction) -> Any
    ) {
        self.item = item
        self.menu = menu
        self.offered = offered
        self.rulesRead = rulesRead
        self.target = target
        self.selector = selector
        self.box = box
    }

    /// The room's rules were read, and the row now offers `now`: a menu opened before them adds what they allow as its
    /// last group, once. Returns what it added.
    @discardableResult
    package func rulesArrived(offering now: [TimelineRowAction]) -> [TimelineRowAction] {
        guard !rulesRead else {
            return []
        }
        rulesRead = true
        let gained = MessageMenu.gained(opened: offered, now: now)
        guard !gained.isEmpty else {
            return []
        }
        if !menu.items.isEmpty {
            menu.addItem(.separator())
        }
        for entry in gained {
            menu.addItem(MessageMenu.item(of: entry, target: target, selector: selector, box: box))
        }
        offered += gained.map(\.action)
        return gained.map(\.action)
    }
}

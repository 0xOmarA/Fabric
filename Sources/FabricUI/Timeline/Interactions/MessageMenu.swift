package import AppKit
package import FabricPresentation
internal import FabricStrings

/// The message menu (DESIGN.md C65, Slack's More actions menu, `message-actions/015`): the row's actions in groups in
/// Slack's order and Slack's sentence case, each with its symbol and Slack's single-key shortcut, "Delete message…"
/// last in `destructive` red. Slack's groups where Fabric shares them: Edit message first; then, in the place of
/// Slack's own group (Mark unread, Add to saved, reminders), the message's Matrix actions (Add reaction…, Reply in
/// thread, Reply, Forward message…); Copy link and Copy message; Pin to conversation; View source in the place of
/// Slack's Connect to apps; Delete message… alone at the bottom. It is what More in the hover bar, a secondary click on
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
    }

    /// The groups of `actions`, in the menu's order; empty groups are left out.
    package static func groups(of actions: [TimelineRowAction]) -> [[Entry]] {
        let order: [[TimelineRowAction]] = [
            [.showMessage, .openEncryptionSettings], [.edit], [.react, .viewReactions, .replyInThread, .reply, .forward], [.openInMaps, .saveToFile], [.markUnreadFromHere, .copyLink, .copy], [.pin, .unpin], [.pollDetails, .endPoll],
            [.viewSource], [.report], [.cancelUpload], [.delete, .deleteUnsent],
        ]
        return order.map { group in group.filter(actions.contains).map(entry) }.filter { !$0.isEmpty }
    }

    /// The entry of `action`: Slack's words and Slack's single keys (`message-actions/015`: E, L, P, ⌘C, delete), which
    /// choose the item while the card shows; Slack's R and T for a reaction and a thread reply.
    static func entry(_ action: TimelineRowAction) -> Entry {
        switch action {
        case .react: Entry(action: action, title: L10n.actionsMenuAddReaction(), symbol: .fabricFaceSmilingBadgePlus, key: "r", modifiers: [], destructive: false)
        case .viewReactions: Entry(action: action, title: L10n.messageMenuViewReactions(), symbol: .fabricFaceSmiling, key: "", modifiers: [], destructive: false)
        case .reply: Entry(action: action, title: L10n.actionReply(), symbol: .arrowshapeTurnUpLeft, key: "", modifiers: [], destructive: false)
        case .replyInThread: Entry(action: action, title: L10n.messageMenuReplyInThread(), symbol: .textBubble, key: "t", modifiers: [], destructive: false)
        case .edit: Entry(action: action, title: L10n.actionsMenuEditMessage(), symbol: .pencil, key: "e", modifiers: [], destructive: false)
        case .copy: Entry(action: action, title: L10n.messageMenuCopy(), symbol: .docOnDoc, key: "c", modifiers: .command, destructive: false)
        case .copyLink: Entry(action: action, title: L10n.messageMenuCopyLink(), symbol: .link, key: "l", modifiers: [], destructive: false)
        // Slack's U is bound by the shortcut registry, not here.
        case .markUnreadFromHere:
            Entry(action: action, title: L10n.messageMenuMarkUnread(), symbol: .messageBadge, key: "", modifiers: [], destructive: false)
        case .forward: Entry(action: action, title: L10n.messageMenuForward(), symbol: .arrowshapeTurnUpRight, key: "", modifiers: [], destructive: false)
        case .pin: Entry(action: action, title: L10n.messageMenuPin(), symbol: .pin, key: "p", modifiers: [], destructive: false)
        case .unpin: Entry(action: action, title: L10n.messageMenuUnpin(), symbol: .pinSlash, key: "p", modifiers: [], destructive: false)
        case .viewSource:
            Entry(action: action, title: L10n.messageMenuViewSource(), symbol: .chevronLeftForwardslashChevronRight, key: "", modifiers: [], destructive: false)
        case .delete: Entry(action: action, title: L10n.messageMenuDelete(), symbol: .trash, key: "\u{8}", modifiers: [], destructive: true)
        case .report: Entry(action: action, title: L10n.messageMenuReport(), symbol: .flag, key: "", modifiers: [], destructive: false)
        case .loadMissing: Entry(action: action, title: L10n.timelineGapLoad(), symbol: .arrowDown, key: "", modifiers: [], destructive: false)
        case .showMessage: Entry(action: action, title: L10n.timelineShowMessage(), symbol: .eye, key: "", modifiers: [], destructive: false)
        case .openEncryptionSettings:
            Entry(action: action, title: L10n.timelineEncryptionSettings(), symbol: .checkmarkShield, key: "", modifiers: [], destructive: false)
        case .cancelUpload: Entry(action: action, title: L10n.actionCancelUpload(), symbol: .xmark, key: "", modifiers: [], destructive: true)
        case .saveToFile: Entry(action: action, title: L10n.actionSaveToFile(), symbol: .squareAndArrowDown, key: "", modifiers: [], destructive: false)
        case .openInMaps: Entry(action: action, title: L10n.actionOpenInMaps(), symbol: .locationFill, key: "", modifiers: [], destructive: false)
        case .endPoll: Entry(action: action, title: L10n.actionEndPoll(), symbol: .chartBarXaxis, key: "", modifiers: [], destructive: false)
        case .pollDetails: Entry(action: action, title: L10n.actionPollDetails(), symbol: .chartBarXaxis, key: "", modifiers: [], destructive: false)
        case .open:
            // Opening is a double click or Space on the row, as in Slack, never a menu item; VoiceOver offers it.
            Entry(action: action, title: L10n.actionOpen(), symbol: .eye, key: "", modifiers: [], destructive: false)
        case .deleteUnsent:
            // A message still waiting to be sent: it goes from the queue at once, and nothing reaches the server.
            Entry(action: action, title: L10n.messageMenuDeleteUnsent(), symbol: .trash, key: "\u{8}", modifiers: [], destructive: true)
        case .restoreFromRecoveryKey, .importKeys, .setUpRecovery, .verifyThisMac:
            // An unreadable message's fixes stand on its line and in Why?, never in the message menu.
            Entry(action: action, title: action.title, symbol: .checkmarkShield, key: "", modifiers: [], destructive: false)
        case .explainUnreadable:
            // Why? opens over the row's own link, never from the menu.
            Entry(action: action, title: action.title, symbol: .xmarkShield, key: "", modifiers: [], destructive: false)
        case .tryAgain, .sendNow, .sendUnencrypted, .sendAsFile, .learnMore, .contactAdministrator, .contactServerSupport, .reviewDevices, .sendAnyway, .dismissNotice:
            // An unsent message's fixes sit in its own fix menu, never in the message menu's groups.
            Entry(action: action, title: action.title, symbol: .exclamationmarkCircle, key: "", modifiers: [], destructive: false)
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
        item.keyEquivalentModifierMask = entry.modifiers
        item.target = target
        item.representedObject = box(entry.action)
        if entry.destructive {
            item.identifier = MenuCard.destructive
            item.attributedTitle = NSAttributedString(string: entry.title, attributes: [.foregroundColor: FabricColor.color(.destructive), .font: font])
        }
        return item
    }

    /// The actions a menu that offered `opened` gains once the room's rules are read and its row offers `now`: those
    /// `now` adds, in the menu's order. Nothing when the rules refuse what they gate, or allow nothing new.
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

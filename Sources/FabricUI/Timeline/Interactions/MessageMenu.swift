package import AppKit
internal import FabricPresentation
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
            [.showMessage, .openEncryptionSettings], [.edit], [.react, .viewReactions, .replyInThread, .reply, .forward], [.openInMaps, .saveToFile], [.copyLink, .copy], [.pin, .unpin], [.pollDetails, .endPoll],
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
        case .tryAgain, .sendNow, .sendUnencrypted, .sendAsFile, .learnMore, .contactAdministrator, .reviewDevices, .sendAnyway, .dismissNotice:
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
                let item = styledItem(title: entry.title, symbol: entry.symbol, action: selector, key: entry.key)
                item.keyEquivalentModifierMask = entry.modifiers
                item.target = target
                item.representedObject = box(entry.action)
                if entry.destructive {
                    item.identifier = MenuCard.destructive
                    item.attributedTitle = NSAttributedString(string: entry.title, attributes: [.foregroundColor: FabricColor.color(.destructive), .font: font])
                }
                menu.addItem(item)
            }
        }
        return menu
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

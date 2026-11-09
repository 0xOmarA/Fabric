package import AppKit
internal import FabricPresentation
internal import FabricStrings

/// The message menu (DESIGN.md C65, Slack's More actions menu, `message-actions/015`): the row's actions in groups, in
/// Slack's order, each with its 13.5 pt symbol and key equivalent, destructive items last in `destructive` ink. It is
/// what More in the hover bar, a secondary click on a row and the thread card's ⋯ open. Actions the row does not offer
/// are absent. Its last section, the message's delivery and who has seen it, is `MessageMenuReceipts`'.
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
        let order: [[TimelineRowAction]] = [[.react], [.reply, .replyInThread], [.edit], [.copy, .copyLink, .forward], [.pin, .unpin], [.viewSource], [.delete]]
        return order.map { group in group.filter(actions.contains).map(entry) }.filter { !$0.isEmpty }
    }

    /// The entry of `action`.
    static func entry(_ action: TimelineRowAction) -> Entry {
        switch action {
        case .react: Entry(action: action, title: L10n.actionsMenuAddReaction(), symbol: .fabricFaceSmilingBadgePlus, key: "t", modifiers: .command, destructive: false)
        case .reply: Entry(action: action, title: L10n.actionReply(), symbol: .arrowshapeTurnUpLeft, key: "r", modifiers: .command, destructive: false)
        case .replyInThread:
            Entry(action: action, title: L10n.actionReplyInThread(), symbol: .textBubble, key: "r", modifiers: [.command, .shift], destructive: false)
        case .edit: Entry(action: action, title: L10n.actionsMenuEditMessage(), symbol: .pencil, key: "e", modifiers: .command, destructive: false)
        case .copy: Entry(action: action, title: L10n.actionCopy(), symbol: .docOnDoc, key: "c", modifiers: .command, destructive: false)
        case .copyLink: Entry(action: action, title: L10n.actionCopyLink(), symbol: .link, key: "", modifiers: [], destructive: false)
        case .forward: Entry(action: action, title: L10n.actionsMenuForward(), symbol: .arrowshapeTurnUpRight, key: "", modifiers: [], destructive: false)
        case .pin: Entry(action: action, title: L10n.actionsMenuPin(), symbol: .pin, key: "", modifiers: [], destructive: false)
        case .unpin: Entry(action: action, title: L10n.actionsMenuUnpin(), symbol: .pinSlash, key: "", modifiers: [], destructive: false)
        case .viewSource:
            Entry(action: action, title: L10n.actionViewSource(), symbol: .chevronLeftForwardslashChevronRight, key: "", modifiers: [], destructive: false)
        case .delete: Entry(action: action, title: L10n.actionsMenuUndoSend(), symbol: .trash, key: "", modifiers: [], destructive: true)
        case .loadMissing: Entry(action: action, title: L10n.timelineGapLoad(), symbol: .arrowDown, key: "", modifiers: [], destructive: false)
        case .tryAgain, .sendAsFile, .learnMore, .contactAdministrator, .reviewDevices, .sendAnyway, .deleteUnsent:
            // An unsent message's fixes sit in its own fix menu, never in the message menu's groups.
            Entry(action: action, title: action.title, symbol: .exclamationmarkCircle, key: "", modifiers: [], destructive: action == .deleteUnsent)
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

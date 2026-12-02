internal import AppKit
package import FabricComponents
internal import FabricPlatform
internal import FabricStrings

/// The message action strip with the app's design and window policies.
extension TimelineHoverBar {
    /// Creates the message action strip with the application's design and native window policies.
    package convenience init() {
        self.init(
            // The bar is named for what it is; its ⋯ is the cell named More Actions.
            title: L10n.shortcutMessageMore(), ink: FabricColor.color(.glassLabel), hoverInk: FabricColor.color(.rowHover),
            edgeInk: FabricColor.color(.hairline), surface: FabricColor.color(.cardBackground), emojiFont: FabricFont.font(size: HoverBarMetrics.emoji, weight: .regular, design: .standard),
            cellContent: Self.content(for:))
        installOnButton = { button in
            (button as? ActionButtonView)?.keyboardNavigation = { [weak button] in
                button.map { ShellWindow.keyboardNavigation(for: $0) } ?? false
            }
            let hand = PointerHand()
            hand.install(on: button)
            return hand
        }
        pointerInWindow = { [weak self] in
            guard let self, let window = FormKit.window(of: self) else { return nil }
            return SuiteTrackingLocation.point(in: window) ?? window.mouseLocationOutsideOfEventStream
        }
        hitAt = { [weak self] point in
            if case .view(let hit)? = self?.windowHit(at: point) { return hit }
            return nil
        }
        onLookChange = { HoverWork.lookChanges += 1 }
    }

    /// Prepares each message action's text and symbol.
    private static func content(for cell: Cell) -> CellContent {
        let size = HoverBarMetrics.symbol
        switch cell {
        case .emoji(let key):
            return CellContent(L10n.actionsReactWith(key: key))
        case .addReaction:
            let title = L10n.actionsAddReaction()
            return CellContent(title, hint: L10n.actionsTooltipWithKeys(action: title, keys: "⌘T"), image: FabricSymbol.image(SymbolUse(.fabricFaceSmilingBadgePlus, size)))
        case .reply:
            let title = L10n.actionReply()
            return CellContent(title, hint: L10n.actionsTooltipWithKeys(action: title, keys: "⌘R"), image: FabricSymbol.image(SymbolUse(.arrowshapeTurnUpLeft, size)))
        case .replyInThread:
            let title = L10n.actionReplyInThread()
            return CellContent(title, hint: L10n.actionsTooltipWithKeys(action: title, keys: "⇧⌘R"), image: FabricSymbol.image(SymbolUse(.textBubble, size)))
        case .forward:
            return CellContent(L10n.actionsMenuForward(), image: FabricSymbol.image(SymbolUse(.arrowshapeTurnUpRight, size)))
        case .more:
            return CellContent(L10n.actionsMoreActions(), image: FabricSymbol.image(SymbolUse(.ellipsis, size)).map(CallControlCircle.upright))
        }
    }
}

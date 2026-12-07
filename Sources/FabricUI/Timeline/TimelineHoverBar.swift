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
            title: L10n.shortcutMessageMore(), cellColours: Self.cellColours, edgeInk: FabricColor.color(.actionsBarRing), surface: FabricColor.color(.cardBackground), emojiFont: FabricFont.font(size: HoverBarMetrics.emoji, weight: .regular, design: .standard),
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

    /// Slack's message action: #ABABAD in dark, its primary content #D1D2D3 on #E8E8E8 at 4% while hovered (the reference
    /// Slack, 2026-12-05), held at that same fill as Slack's is; on in `hairline`.
    private static var cellColours: IconButtonColours {
        IconButtonColours(
            ink: FabricColor.color(.messageActionGlyph), hoverInk: FabricColor.color(.messageActionGlyphHover), hover: FabricColor.color(.messageActionHover),
            pressed: FabricColor.color(.messageActionHover), selected: FabricColor.color(.hairline))
    }

    /// Prepares each message action's text and symbol.
    private static func content(for cell: Cell) -> CellContent {
        let size = HoverBarMetrics.symbol
        switch cell {
        case .emoji(let key):
            return CellContent(L10n.actionsReactWith(key: key))
        case .addReaction:
            let title = L10n.actionsAddReaction()
            return CellContent(title, hint: L10n.actionsTooltipWithKeys(action: title, keys: "⌘T"), image: SlackComposerGlyph.addReaction.image(side: HoverBarMetrics.slackGlyph))
        case .reply:
            let title = L10n.actionReply()
            return CellContent(title, hint: L10n.actionsTooltipWithKeys(action: title, keys: "⌘R"), image: FabricSymbol.image(SymbolUse(.arrowshapeTurnUpLeft, size)))
        case .replyInThread:
            let title = L10n.actionReplyInThread()
            return CellContent(title, hint: L10n.actionsTooltipWithKeys(action: title, keys: "⇧⌘R"), image: SlackComposerGlyph.threads.image(side: HoverBarMetrics.slackGlyph))
        case .forward:
            return CellContent(L10n.actionsMenuForward(), image: SlackComposerGlyph.shareMessage.image(side: HoverBarMetrics.slackGlyph))
        case .openInConversation:
            return CellContent(L10n.actionsOpenInConversation(), image: SlackComposerGlyph.openInChannel.image(side: HoverBarMetrics.slackGlyph))
        case .viewThread:
            return CellContent(L10n.actionsViewThread(), image: SlackComposerGlyph.threads.image(side: HoverBarMetrics.slackGlyph))
        case .replyToThread:
            return CellContent(L10n.actionsReplyToThread(), image: SlackComposerGlyph.threads.image(side: HoverBarMetrics.slackGlyph))
        case .more:
            return CellContent(L10n.actionsMoreActions(), hint: L10n.tooltipMoreActions(), image: SlackComposerGlyph.ellipsisVertical.image(side: HoverBarMetrics.slackGlyph))
        }
    }
}

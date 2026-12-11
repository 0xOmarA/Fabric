package import AppKit
package import FabricComponents
internal import FabricStrings

/// Connects the toolbar band's native controls to the window menu and search routes (DESIGN 3.3.2).
package final class ToolbarBandView: ToolbarBand {
    /// The controls' height, also the constraint of the native toolbar item.
    package static let controlHeight = FabricMetric[.toolbarItem]
    /// The earliest edge of Back, clear of the window controls.
    package static let arrowsFloor = FabricMetric[.bandArrowsFloor]
    /// Help's centre before the window's trailing edge.
    package static let helpTrailing = FabricMetric[.bandHelpTrailing]
    /// Forward's centre before search's leading edge.
    package static let forwardBeforeSearch = MetricToken.backForward.numbers[2]
    /// Back's centre before Forward's.
    package static let arrowPitch = MetricToken.backForward.numbers[1]
    /// The search field's measured narrowest and widest resting widths.
    package static let searchWidths = MetricToken.searchFieldWidth.numbers[0]...MetricToken.searchFieldWidth.numbers[1]
    /// The gap between the expanded search field and Help.
    package static let searchBeforeHelp: CGFloat = 8
    /// History's centre before the search field's leading edge, as Slack's clock stands after Forward.
    package static let historyBeforeSearch: CGFloat = 22
    /// History's clock, Slack's glyph.
    package static let historyGlyphSide: CGFloat = 20
    /// History's button, Slack's, whose plate shows under the pointer, unlike the arrows'.
    package static let historyShape = IconButtonShape(side: 26, radius: 4)
    /// How much of the search field's ink History's plate takes.
    private static let historyHoverShare: CGFloat = 0.8
    /// History's plate under the pointer: Slack draws it in its search field's ink, a little fainter.
    private static var historyHover: NSColor {
        NSColor(name: nil) { native in
            let fill = FabricColor.resolved(.bandSearchFill, in: DesignAppearance(native, contrast: .standard)).color
            return fill.withAlphaComponent(fill.alphaComponent * historyHoverShare)
        }
    }
    /// Help's question mark, measured at 18 pt in the title band.
    package static let helpGlyph = SymbolUse(.questionmarkCircle, 18)
    /// The placement reads the same measurements in the native toolbar and offscreen.
    private static let bandMetrics = ToolbarBandMetrics(
        controlHeight: controlHeight, arrowsFloor: arrowsFloor, helpTrailing: helpTrailing,
        forwardBeforeSearch: forwardBeforeSearch, arrowPitch: arrowPitch, searchWidths: searchWidths,
        searchBeforeHelp: searchBeforeHelp, defaultLeading: FabricMetric[.railWidth] + MainSplitViewController.listWidth,
        historyBeforeSearch: historyBeforeSearch, historySide: historyShape.side)

    /// The native Back action.
    package let back: IconButtonView
    /// The native Forward action.
    package let forward: IconButtonView
    /// Opens Fabric Help through the same action as its menu item.
    package let help: IconButtonView
    /// Slack's History: opens the card of recently viewed conversations; the window sets its target and action.
    package let historyMenu: IconButtonView
    /// The native search field, which owns query tokens and the active editor.
    package let searchField: BandSearchField

    /// Connects the band's four mounted controls to the existing responder chain.
    package init(searchField: BandSearchField = BandSearchField()) {
        let back = Self.glyphButton(nil, label: L10n.toolbarBack())
        let forward = Self.glyphButton(nil, label: L10n.toolbarForward())
        let help = Self.glyphButton(FabricSymbol.image(Self.helpGlyph), label: L10n.menuFabricHelp())
        let clock = SlackComposerGlyph.clock.image(side: Self.historyGlyphSide)
        clock.isTemplate = true
        let historyMenu = Self.glyphButton(clock, label: L10n.toolbarHistory(), shape: Self.historyShape, hover: Self.historyHover)
        self.back = back
        self.forward = forward
        self.help = help
        self.historyMenu = historyMenu
        self.searchField = searchField
        super.init(
            back: back, forward: forward, historyMenu: historyMenu, search: searchField, help: help, metrics: Self.bandMetrics,
            arrowImages: Self.arrowImages)
        addSubview(searchField.filters)
        identifier = NSUserInterfaceItemIdentifier("fabric.toolbar.band")
        back.identifier = NSUserInterfaceItemIdentifier("fabric.toolbar.back")
        forward.identifier = NSUserInterfaceItemIdentifier("fabric.toolbar.forward")
        help.identifier = NSUserInterfaceItemIdentifier("fabric.toolbar.help")
        historyMenu.identifier = NSUserInterfaceItemIdentifier("fabric.toolbar.history")
        back.action = FabricMenuAction.goBack.selector
        forward.action = FabricMenuAction.goForward.selector
        help.action = FabricMenuAction.showFabricHelp.selector
        showTooltips()
        ShortcutBindings.shared.observe(self) { [weak self] in self?.showTooltips() }
    }

    /// Slack's title-bar tooltips: their names over the current shortcuts' caps, further under the bar's buttons.
    private func showTooltips() {
        back.slackTooltip = ShortcutCatalog.tooltip(for: WindowShortcuts.back, title: L10n.tooltipBackInHistory(), placement: Self.tooltipBelow)
        forward.slackTooltip = ShortcutCatalog.tooltip(
            for: WindowShortcuts.forward, title: L10n.tooltipForwardInHistory(), placement: Self.tooltipBelow)
        historyMenu.slackTooltip = SlackTooltip(L10n.tooltipHistory(), placement: Self.tooltipBelow)
        help.slackTooltip = ShortcutCatalog.tooltip(
            for: NavigationShortcuts.help, title: L10n.tooltipHelp(), placement: TooltipPlacement(.belowTrailing, distance: Self.tooltipBelow.distance))
    }

    /// Slack hangs the title bar's tooltips from the bar's band rather than from its buttons.
    private static let tooltipBelow = TooltipPlacement(.below, distance: 8)

    /// Bands are composed with the window's actions.
    package required init?(coder: NSCoder) { nil }

    /// A plain glyph button of the band (Slack's title-bar arrows and Help): the icon button with no plate and no
    /// hover unless given one (History's), its glyph in `railGlyph`, fainter while pressed and the whole button at 42
    /// percent while disabled, with the window's keyboard policy and pointing hand.
    package static func glyphButton(_ glyph: NSImage?, label: String, shape: IconButtonShape = .header, hover: NSColor? = nil) -> IconButtonView {
        let ink = FabricColor.color(.railGlyph)
        let button = IconButtonView(
            image: glyph, label: VoiceOverText.withoutKeys(label), tooltip: label, shape: shape,
            colours: IconButtonColours(ink: ink, hover: hover, pressedInk: ink.withAlphaComponent(ToolbarBandMetrics.pressedGlyphOpacity)))
        button.disabledAlpha = ToolbarBandMetrics.disabledOpacity
        let hand = PointerHand()
        KeyStopButton.installShellInput(on: button, pointerHand: hand)
        button.hostInstallation = hand
        if hover != nil {
            button.attachPointer()
        }
        return button
    }

    /// The measured arrow, with 14 pt of regular-weight ink on the native face.
    package static func arrow(_ name: SymbolName) -> SymbolUse { SymbolUse(name, 15.5) }

    /// Points the history images in the direction of movement through the window.
    private static func arrowImages(_ direction: NSUserInterfaceLayoutDirection) -> (back: NSImage?, forward: NSImage?) {
        let (backward, onward) = direction == .rightToLeft ? (SymbolName.arrowRight, SymbolName.arrowLeft) : (.arrowLeft, .arrowRight)
        return (FabricSymbol.image(arrow(backward)), FabricSymbol.image(arrow(onward)))
    }

    /// The field's leading edge in window coordinates, measured from the window's leading edge.
    package static func searchLeading(contentLeading: CGFloat) -> CGFloat { bandMetrics.searchLeading(contentLeading: contentLeading) }

    /// The field's resting leading edge for the window's current conversation position.
    package var restingSearchLeading: CGFloat { Self.searchLeading(contentLeading: contentLeading) }

    /// The resting width before the band trims the field at Help.
    package static func searchWidth(leading: CGFloat, windowWidth: CGFloat) -> CGFloat { bandMetrics.searchWidth(leading: leading, windowWidth: windowWidth) }
}

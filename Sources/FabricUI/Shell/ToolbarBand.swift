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
    /// Help's question mark, measured at 18 pt in the title band.
    package static let helpGlyph = SymbolUse(.questionmarkCircle, 18)
    /// The placement reads the same measurements in the native toolbar and offscreen.
    private static let bandMetrics = ToolbarBandMetrics(
        controlHeight: controlHeight, arrowsFloor: arrowsFloor, helpTrailing: helpTrailing,
        forwardBeforeSearch: forwardBeforeSearch, arrowPitch: arrowPitch, searchWidths: searchWidths,
        searchBeforeHelp: searchBeforeHelp, defaultLeading: FabricMetric[.railWidth] + MainSplitViewController.listWidth)

    /// The native Back action.
    package let back: BandGlyphButton
    /// The native Forward action.
    package let forward: BandGlyphButton
    /// Opens Fabric Help through the same action as its menu item.
    package let help: BandGlyphButton
    /// The native search field, which owns query tokens and the active editor.
    package let searchField: BandSearchField

    /// Connects the band's four mounted controls to the existing responder chain.
    package init(searchField: BandSearchField = BandSearchField()) {
        let back = BandGlyphButton(glyph: nil, label: L10n.toolbarBack())
        let forward = BandGlyphButton(glyph: nil, label: L10n.toolbarForward())
        let help = BandGlyphButton(glyph: FabricSymbol.image(Self.helpGlyph), label: L10n.menuFabricHelp())
        self.back = back
        self.forward = forward
        self.help = help
        self.searchField = searchField
        super.init(back: back, forward: forward, search: searchField, help: help, metrics: Self.bandMetrics, arrowImages: Self.arrowImages)
        identifier = NSUserInterfaceItemIdentifier("fabric.toolbar.band")
        back.identifier = NSUserInterfaceItemIdentifier("fabric.toolbar.back")
        forward.identifier = NSUserInterfaceItemIdentifier("fabric.toolbar.forward")
        help.identifier = NSUserInterfaceItemIdentifier("fabric.toolbar.help")
        back.action = FabricMenuAction.goBack.selector
        forward.action = FabricMenuAction.goForward.selector
        help.action = FabricMenuAction.showFabricHelp.selector
    }

    /// Bands are composed with the window's actions.
    package required init?(coder: NSCoder) { nil }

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

/// A plain glyph button of the band (Slack's title-bar arrows and Help): no bezel and no glass, the glyph in
/// `railGlyph` centred in a 28 pt square at the size it was made, drawn at 42 percent while disabled.
package final class BandGlyphButton: KeyStopButton {
    /// A button showing the template image `glyph`, labelled `label`.
    package init(glyph: NSImage?, label: String) {
        super.init(frame: CGRect(x: 0, y: 0, width: 28, height: 28))
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        image = glyph
        toolTip = label
        setVoiceOverLabel(label)
        setButtonType(.momentaryChange)
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Drawn at 42 percent while there is nowhere to go.
    override package var isEnabled: Bool {
        didSet {
            alphaValue = isEnabled ? 1 : 0.42
        }
    }

    /// The glyph in `railGlyph`, centred: drawn here rather than by the cell, so it shows in an offscreen render as on
    /// screen.
    override package func draw(_ dirtyRect: NSRect) {
        guard let image else {
            return
        }
        var tinted = image
        effectiveAppearance.performAsCurrentDrawingAppearance {
            tinted = BandSearchField.tinted(image, FabricColor.color(.railGlyph))
        }
        let size = tinted.size
        let rect = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
        tinted.draw(in: rect, from: .zero, operation: .sourceOver, fraction: isHighlighted ? 0.7 : 1, respectFlipped: true, hints: nil)
    }
}

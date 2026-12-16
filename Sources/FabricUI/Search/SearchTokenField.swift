package import AppKit
internal import FabricStrings
package import FabricComponents
internal import FabricTextLayout

/// The parsed range and meaning of one visible search modifier.
package typealias SearchFieldToken = FabricComponents.SearchFieldToken
/// The semantic kind of the modifier, supplied by the query parser.
package typealias SearchFieldTokenKind = FabricComponents.SearchFieldTokenKind

/// Supplies the Fabric theme and accessibility edit handlers to the library search field.
package final class BandSearchField: ToolbarSearchField {
    /// The magnifier in the title band.
    package static let glyph = SymbolUse(.magnifyingglass, ToolbarSearchMetrics.magnifier)
    /// The thin clear cross instead of a filled circle.
    package static let clearGlyph = SymbolUse(.xmark, ToolbarSearchMetrics.clearGlyph)
    /// The ink opacity for secondary marks in the standard light band.
    package static let secondaryOpacity = ToolbarSearchMetrics.secondaryOpacity
    /// The toolbar's query font.
    static var font: NSFont {
        FabricFont.font(size: ToolbarSearchMetrics.font, weight: .regular, design: .standard)
    }

    package let filters = IconButton(symbol: SymbolUse(.line3HorizontalDecrease, 15), label: L10n.searchQuickFiltersLabel())

    /// Configures toolbar and expanded appearances on the same native field.
    package init() {
        super.init(
            style: ToolbarSearchStyle(
                font: Self.font, expandedFont: FabricFont.font(size: ToolbarSearchMetrics.expandedFont, weight: .regular, design: .standard),
                glyph: FabricSymbol.image(Self.glyph), clearGlyph: FabricSymbol.image(Self.clearGlyph),
                expandedGlyph: IconOutline.search.image(side: 20), expandedClear: Self.clearWords(), palette: Self.palette,
                window: FormKit.window(of:)),
            height: ToolbarBandView.controlHeight, identifier: NSUserInterfaceItemIdentifier("fabric.toolbar.search"))
        filters.isHidden = true
        filters.pressedFill = .searchSuggestionSelected
        filters.toolTip = L10n.searchQuickFiltersLabel()
    }

    /// Fields are built in code.
    package required init?(coder: NSCoder) { nil }

    /// Slack's "Clear" in the panel's editor row, as a template the field tints.
    private static func clearWords() -> NSImage {
        let words = L10n.searchFieldClear() as NSString
        let font = FabricFont.font(size: 13, weight: .regular, design: .standard)
        let size = NSSize(width: ceil(words.size(withAttributes: [.font: font]).width), height: 16)
        let image = NSImage(size: size, flipped: true) { rect in
            let baseline = rect.midY + (font.ascender + font.descender) / 2
            words.draw(at: CGPoint(x: 0, y: baseline - font.ascender), withAttributes: [.font: font, .foregroundColor: NSColor.black])
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = L10n.searchFieldClear()
        return image
    }

    /// Resolves the band's secondary ink including its measured light-mode opacity.
    package static func secondaryInk(in appearance: DesignAppearance) -> NSColor {
        let label = FabricColor.resolved(.railLabel, in: appearance).color
        guard !appearance.isDark, !appearance.isHighContrast else { return label }
        return label.withAlphaComponent(label.alphaComponent * secondaryOpacity)
    }

    /// Resolves all colors in the field's current appearance.
    private static func palette(_ appearance: NSAppearance) -> ToolbarSearchPalette {
        let design = DesignAppearance(appearance)
        return ToolbarSearchPalette(
            band: FabricColor.resolved(.bandSearchFill, in: design).color,
            query: FabricColor.resolved(.railGlyph, in: design).color,
            hint: FabricColor.resolved(.railLabel, in: design).color,
            body: FabricColor.resolved(.bodyText, in: design).color,
            meta: FabricColor.resolved(.searchQuietText, in: design).color,
            clearInk: secondaryInk(in: design),
            tokenFill: FabricColor.resolved(.searchTokenFill, in: design).color,
            tokenInk: FabricColor.resolved(.searchTokenText, in: design).color)
    }
}

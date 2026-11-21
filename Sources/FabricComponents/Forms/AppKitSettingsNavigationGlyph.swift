package import AppKit

/// The decorative symbol of a Settings navigation row, with ink supplied by the same state as the row's name.
package final class AppKitSettingsNavigationGlyph: NSImageView {
    /// A pane's monochrome symbol.
    package static let paneSize: CGFloat = 13
    /// The Add Account symbol inside its tile.
    package static let commandSize: CGFloat = 11

    /// A symbol that stays at its native, configured size.
    package init() {
        super.init(frame: .zero)
        imageScaling = .scaleNone
        cell?.setAccessibilityElement(false)
    }

    /// The row supplies its configured symbol and selection ink.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Applies the row's ink in the symbol configuration so AppKit's table emphasis cannot retint it.
    package func show(_ symbol: NSImage?, ink: NSColor) {
        guard let symbol else {
            image = nil
            return
        }
        let tint = NSImage.SymbolConfiguration(paletteColors: [ink])
        let configuration = symbol.symbolConfiguration?.applying(tint) ?? tint
        let coloured = symbol.withSymbolConfiguration(configuration)
        coloured?.isTemplate = false
        image = coloured
    }

    /// The symbol's ink stays opaque over the inactive selection plate.
    override package var allowsVibrancy: Bool { false }

    /// The row supplies the spoken label and selection state.
    override package func isAccessibilityElement() -> Bool { false }
}

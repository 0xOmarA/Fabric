package import AppKit

/// Resolves the semantic colors of a search suggestion in its current appearance.
package struct SearchSuggestionPalette {
    /// The primary text and symbols.
    package let body: NSColor
    /// The sender name of a message preview.
    package let name: NSColor
    /// The secondary text and quiet symbols.
    package let meta: NSColor
    /// Action text.
    package let link: NSColor
    /// Borders and dividers.
    package let edge: NSColor
    /// Small tiles and the selected message card.
    package let tile: NSColor
    /// The selected chip or plain suggestion.
    package let selection: NSColor
    /// Foreground on the selection.
    package let selectedInk: NSColor
    /// The key hints' words.
    package let hint: NSColor
    /// Matched words in a message's line.
    package let match: NSColor
    /// A section heading.
    package let heading: NSColor
    /// A key hint's keycap.
    package let keycap: NSColor
    /// The quiet selection that shows the Enter keycap.
    package let soft: NSColor
    /// The Enter keycap's bottom edge.
    package let keycapEdge: NSColor?

    /// Supplies the host theme's search roles.
    package init(
        body: NSColor, name: NSColor, meta: NSColor, link: NSColor, edge: NSColor, tile: NSColor, selection: NSColor, selectedInk: NSColor,
        hint: NSColor? = nil, match: NSColor? = nil, heading: NSColor? = nil, keycap: NSColor? = nil, soft: NSColor? = nil, keycapEdge: NSColor? = nil
    ) {
        self.keycap = keycap ?? tile
        self.soft = soft ?? selection
        self.keycapEdge = keycapEdge
        self.heading = heading ?? meta
        self.hint = hint ?? meta
        self.match = match ?? body
        self.body = body
        self.name = name
        self.meta = meta
        self.link = link
        self.edge = edge
        self.tile = tile
        self.selection = selection
        self.selectedInk = selectedInk
    }
}

/// The desktop search suggestion's single-line label.
func suggestionLabel(_ font: NSFont) -> NSTextField {
    // Its capitals on the middle of its frame (`CentredLineCell`): AppKit's line box put a row's words 0.52 pt low.
    let label = CentredLineLabel(centring: "")
    label.font = font
    label.maximumNumberOfLines = 1
    label.lineBreakMode = .byTruncatingTail
    label.cell?.truncatesLastVisibleLine = true
    label.drawsBackground = false
    label.isSelectable = false
    return label
}

/// A decorative symbol whose containing suggestion supplies its spoken name.
final class SearchSuggestionGlyph: NSImageView {
    /// Suppresses the system symbol's own accessibility element.
    override init(frame: NSRect) {
        super.init(frame: frame)
        cell?.setAccessibilityElement(false)
    }

    /// Symbols are installed by the suggestion.
    required init?(coder: NSCoder) { nil }

    /// The suggestion supplies the accessibility element.
    override func isAccessibilityElement() -> Bool { false }

    /// The symbol contributes no separate spoken name.
    override func accessibilityLabel() -> String? { nil }
}

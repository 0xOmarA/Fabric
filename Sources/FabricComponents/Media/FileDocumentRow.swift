package import AppKit

/// A document thumbnail, filename, metadata and the file's available actions.
package final class FileDocumentRow: FileEntryCard {
    /// The document preview's rounded container.
    private let thumbnail = NSView()
    /// The native document symbol when the entry has no preview.
    private let glyph = NSImageView()
    /// The filename can use a second line at compact widths.
    package let nameLabel = NSTextField(wrappingLabelWithString: "")
    /// The sender and date line.
    package let lineLabel = NSTextField(labelWithString: "")
    /// Draws the selected or hover treatment above the card.
    private let stateLayer = CALayer()
    /// Resolves the passive card, text and interactive colours in the current appearance.
    private let colours: (NSAppearance) -> DocumentCardColours
    /// The width the two lines leave for the complete action set.
    private let reservedActionWidth: CGFloat
    /// The entry is selected in the collection.
    private var selected = false
    /// The collection has keyboard focus.
    private var focused = false
    /// The current pointer is over the entry.
    private var hovered = false
    /// The measured name on one line at its reading size, including the text cell insets.
    private var naturalNameWidth: CGFloat = 0

    /// Arranges the row's text and thumbnail around its available actions.
    package init(
        nameFont: NSFont, metaFont: NSFont, symbol: NSImage?, actions: NSView,
        actionHeight: CGFloat, actionWidth: @escaping () -> CGFloat, reservedActionWidth: CGFloat,
        colours: @escaping (NSAppearance) -> DocumentCardColours
    ) {
        self.colours = colours
        self.reservedActionWidth = reservedActionWidth
        super.init(actions: actions, actionHeight: actionHeight, actionWidth: actionWidth)
        thumbnail.wantsLayer = true
        thumbnail.layer?.cornerRadius = FileEntryMetrics.documentThumbnailRadius
        thumbnail.layer?.masksToBounds = true
        thumbnail.layer?.contentsGravity = .resizeAspectFill
        glyph.image = symbol
        thumbnail.addSubview(glyph)
        nameLabel.font = nameFont
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.maximumNumberOfLines = 1
        lineLabel.font = metaFont
        lineLabel.lineBreakMode = .byTruncatingTail
        for control in [glyph, nameLabel, lineLabel] as [NSControl] {
            control.setAccessibilityElement(false)
            control.cell?.setAccessibilityElement(false)
        }
        for subview in [thumbnail, nameLabel, lineLabel, actions] { addSubview(subview) }
        wantsLayer = true
        layer?.cornerRadius = FileEntryMetrics.radius
        stateLayer.cornerRadius = FileEntryMetrics.radius
        layer?.insertSublayer(stateLayer, at: 0)
        paint()
    }

    /// Requires the entry's type and commands.
    package required init?(coder: NSCoder) { nil }

    /// Shows the new name and metadata while clearing a recycled thumbnail.
    package func show(name: String, metadata: String) {
        nameLabel.stringValue = name
        nameLabel.toolTip = name
        nameLabel.maximumNumberOfLines = 1
        nameLabel.lineBreakMode = .byTruncatingMiddle
        naturalNameWidth = nameLabel.cell?.cellSize.width ?? 0
        lineLabel.stringValue = metadata
        thumbnail.layer?.contents = nil
        glyph.isHidden = false
        needsLayout = true
    }

    /// Replaces the fallback symbol only when the actual thumbnail arrives.
    package func showThumbnail(_ image: CGImage) {
        thumbnail.layer?.contents = image
        glyph.isHidden = true
    }

    /// Updates the document's selection and hover treatment.
    package func showSelection(_ selected: Bool, focused: Bool, hovered: Bool) {
        self.selected = selected
        self.focused = focused
        self.hovered = hovered
        paint()
        needsLayout = true
    }

    /// The hover or selection layer's visible fill.
    package var fillColour: CGColor? { stateLayer.backgroundColor }

    /// Places the two lines within the width left by the offered actions.
    override package func layout() {
        super.layout()
        let metrics = FileEntryMetrics.self
        stateLayer.frame = bounds
        let height = bounds.height
        let side = metrics.documentThumbnail
        thumbnail.frame = CGRect(x: metrics.gap, y: (height - side) / 2, width: side, height: side)
        let glyphWidth = metrics.fileGlyphWidth
        let glyphHeight = metrics.fileGlyphHeight
        glyph.frame = CGRect(x: (side - glyphWidth) / 2, y: (side - glyphHeight) / 2, width: glyphWidth, height: glyphHeight)
        let x = thumbnail.frame.maxX + metrics.documentGap
        let overlayWidth = actionWidth()
        let actionsLeading = FileDocumentActionLayout.barLeading(rowWidth: bounds.width, textLeading: x, barWidth: overlayWidth)
        actions.frame = CGRect(x: actionsLeading, y: (height - actionHeight) / 2, width: overlayWidth, height: actionHeight)
        let lines = FileDocumentActionLayout.textFrames(in: bounds.size, leading: x, reservedBarWidth: reservedActionWidth, nameWidth: naturalNameWidth)
        nameLabel.maximumNumberOfLines = lines.wrapsName ? 2 : 1
        nameLabel.lineBreakMode = lines.wrapsName ? .byWordWrapping : .byTruncatingMiddle
        nameLabel.frame = lines.name
        lineLabel.frame = lines.metadata
    }

    /// Keeps the card matched to the current light or dark appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// Resolves the shared card and state colours once for each refresh.
    private func paint() {
        let roles = colours(effectiveAppearance)
        thumbnail.layer?.backgroundColor = roles.thumbnail.cgColor
        glyph.contentTintColor = roles.metadata
        nameLabel.textColor = roles.name
        lineLabel.textColor = roles.metadata
        layer?.backgroundColor = roles.fill.cgColor
        stateLayer.backgroundColor = selected ? roles.selected.cgColor : hovered ? roles.hover.cgColor : nil
        layer?.borderWidth = selected && focused ? FileEntryMetrics.selectedEdge : FileEntryMetrics.edge
        layer?.borderColor = (selected && focused ? roles.focus : roles.edge).cgColor
    }
}

/// Document card roles in one resolved appearance.
package struct DocumentCardColours {
    /// The underlying card.
    let fill: NSColor
    /// Its ordinary outline.
    let edge: NSColor
    /// Its focused outline.
    let focus: NSColor
    /// The selected plate.
    let selected: NSColor
    /// The pointer hover plate.
    let hover: NSColor
    /// The thumbnail fallback's background.
    let thumbnail: NSColor
    /// Filename ink.
    let name: NSColor
    /// Metadata and glyph ink.
    let metadata: NSColor

    /// The host resolves the semantic document roles from its current theme.
    package init(fill: NSColor, edge: NSColor, focus: NSColor, selected: NSColor, hover: NSColor, thumbnail: NSColor, name: NSColor, metadata: NSColor) {
        self.fill = fill
        self.edge = edge
        self.focus = focus
        self.selected = selected
        self.hover = hover
        self.thumbnail = thumbnail
        self.name = name
        self.metadata = metadata
    }
}

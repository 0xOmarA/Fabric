package import AppKit

/// A document thumbnail, filename, metadata and the file's available actions.
package final class FileDocumentRow: FileEntryCard {
    /// The document preview's rounded container.
    private let thumbnail = NSView()
    /// The native document symbol when the entry has no preview.
    private let glyph = NSImageView()
    /// The symbol a document without its own tile shows.
    private let symbol: NSImage?
    /// The entry is a PDF, shown as Slack's red tile under its Acrobat mark.
    private var pdf = false
    private var fallbackFill: NSColor?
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
        self.symbol = symbol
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

    /// Shows the new name and metadata while clearing a recycled thumbnail; a PDF shows Slack's red tile and mark.
    package func show(name: String, metadata: String, pdf: Bool = false, fill: NSColor? = nil, icon: NSImage? = nil) {
        nameLabel.stringValue = name
        nameLabel.toolTip = name
        nameLabel.maximumNumberOfLines = 1
        nameLabel.lineBreakMode = .byTruncatingMiddle
        naturalNameWidth = nameLabel.cell?.cellSize.width ?? 0
        lineLabel.stringValue = metadata
        thumbnail.layer?.contents = nil
        glyph.isHidden = false
        self.pdf = pdf
        fallbackFill = fill
        glyph.image = pdf ? IconOutline.pdfMark.image(side: FileEntryMetrics.documentThumbnail) : (icon ?? symbol)
        thumbnail.layer?.cornerRadius = pdf ? FileEntryMetrics.radius : FileEntryMetrics.documentThumbnailRadius
        paint()
        needsLayout = true
    }

    /// Replaces the fallback symbol only when the actual thumbnail arrives; a PDF keeps its mark, as Slack's list does.
    package func showThumbnail(_ image: CGImage) {
        guard !pdf else { return }
        thumbnail.layer?.contents = image
        glyph.isHidden = true
        paint()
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
        let glyphWidth = pdf ? side : metrics.fileGlyphWidth
        let glyphHeight = pdf ? side : metrics.fileGlyphHeight
        glyph.frame = CGRect(x: (side - glyphWidth) / 2, y: (side - glyphHeight) / 2, width: glyphWidth, height: glyphHeight)
        let x = thumbnail.frame.maxX + metrics.documentGap
        let overlayWidth = actionWidth()
        let actionsLeading = FileDocumentActionLayout.barLeading(rowWidth: bounds.width, textLeading: x, barWidth: overlayWidth)
        actions.frame = CGRect(x: actionsLeading, y: (height - actionHeight) / 2, width: overlayWidth, height: actionHeight)
        let lines = FileDocumentActionLayout.textFrames(in: bounds.size, leading: x, reservedBarWidth: reservedActionWidth, nameWidth: naturalNameWidth)
        nameLabel.maximumNumberOfLines = lines.wrapsName ? 2 : 1
        nameLabel.lineBreakMode = lines.wrapsName ? .byWordWrapping : .byTruncatingMiddle
        nameLabel.cell?.truncatesLastVisibleLine = lines.wrapsName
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
        let fill = glyph.isHidden ? roles.thumbnail : (fallbackFill ?? roles.thumbnail)
        thumbnail.layer?.backgroundColor = (pdf ? roles.pdfTile : fill).cgColor
        glyph.contentTintColor = pdf || fallbackFill != nil ? roles.pdfMark : roles.metadata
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
    let pdfTile: NSColor
    /// The mark on a PDF's tile.
    let pdfMark: NSColor

    /// The host resolves the semantic document roles from its current theme.
    package init(
        fill: NSColor, edge: NSColor, focus: NSColor, selected: NSColor, hover: NSColor, thumbnail: NSColor, name: NSColor, metadata: NSColor,
        pdfTile: NSColor = .systemRed, pdfMark: NSColor = .white
    ) {
        self.fill = fill
        self.edge = edge
        self.focus = focus
        self.selected = selected
        self.hover = hover
        self.thumbnail = thumbnail
        self.name = name
        self.metadata = metadata
        self.pdfTile = pdfTile
        self.pdfMark = pdfMark
    }
}

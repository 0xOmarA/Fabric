public import AppKit

/// The conversation's drop destination draws its border and explanation together while a drag can reach it.
open class ConversationDropSurface: NSView {
    /// The card is centred within the dimmed drop target.
    private let card = NSGlassEffectView()
    /// The visual status drawn above the explanation.
    private let glyph = NSImageView()
    /// The drop destination or refusal heading.
    package let titleField = NSTextField(labelWithString: "")
    /// The explanation of the drop's result.
    package let detailField = NSTextField(wrappingLabelWithString: "")
    /// Background, valid destination and unavailable destination colours.
    private let inks: (scrim: NSColor, accepted: NSColor, refused: NSColor)
    /// Whether this drop can become a draft attachment.
    private var accepts = true

    /// The measured heading type size.
    package static let titleSize: CGFloat = 17
    /// The measured explanation type size.
    package static let detailSize: CGFloat = 13
    /// The file or refusal symbol.
    package static let glyphSize: CGFloat = 28
    /// The maximum width of the drop explanation.
    private static let cardWidth: CGFloat = 360
    /// The rounded glass card.
    private static let cardRadius: CGFloat = 16
    /// The frame reserves this much horizontal room outside the card.
    private static let outsideSpace: CGFloat = 48
    /// The vertical card inset.
    private static let verticalInset: CGFloat = 20
    /// The horizontal card inset.
    private static let textInset: CGFloat = 16
    /// The glyph's visual slot.
    private static let glyphSlot: CGFloat = 32
    /// The gap from the glyph to the heading.
    private static let titleGap: CGFloat = 10
    /// The heading line.
    private static let titleHeight: CGFloat = 22
    /// The gap from the heading to the explanation.
    private static let detailGap: CGFloat = 4
    /// The dashed line follows the drop region.
    private static let edgeInset: CGFloat = 8
    /// Rounds the dashed line inside the conversation card.
    private static let edgeRadius: CGFloat = 12
    /// The dashed stroke thickness.
    private static let edgeWidth: CGFloat = 2
    /// The dash and the space after it.
    private static let dashes: [CGFloat] = [6, 4]

    /// Creates the shared drop feedback with the host's type and palette roles.
    package init(
        frame: NSRect, titleFont: NSFont, detailFont: NSFont, titleInk: NSColor, detailInk: NSColor, scrim: NSColor, accepted: NSColor, refused: NSColor
    ) {
        inks = (scrim, accepted, refused)
        super.init(frame: frame)
        card.cornerRadius = Self.cardRadius
        card.style = .regular
        let contents = NSView()
        glyph.imageScaling = .scaleProportionallyUpOrDown
        titleField.font = titleFont
        titleField.textColor = titleInk
        titleField.alignment = .center
        titleField.lineBreakMode = .byTruncatingTail
        detailField.font = detailFont
        detailField.textColor = detailInk
        detailField.alignment = .center
        detailField.maximumNumberOfLines = 3
        for view in [glyph, titleField, detailField] as [NSView] {
            contents.addSubview(view)
            view.setAccessibilityElement(false)
            (view as? NSControl)?.cell?.setAccessibilityElement(false)
        }
        card.contentView = contents
        addSubview(card)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    /// The drop card is assembled in code.
    public required init?(coder: NSCoder) { nil }

    /// Layout starts at the card's top edge.
    override public var isFlipped: Bool { true }

    /// Both clicks and the drag remain with the underlying drop destination.
    override public func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Shows the valid or refused state and its matching spoken feedback.
    package func show(title: String, detail: String, accepts: Bool, symbol: NSImage?) {
        self.accepts = accepts
        titleField.stringValue = title
        detailField.stringValue = detail
        glyph.image = symbol
        glyph.contentTintColor = accepts ? inks.accepted : inks.refused
        setAccessibilityLabel(title)
        setAccessibilityValue(detail)
        needsLayout = true
        needsDisplay = true
    }

    /// Centres the alert inside the available drop region.
    override public func layout() {
        super.layout()
        let width = min(Self.cardWidth, max(bounds.width - Self.outsideSpace, 0))
        let inner = max(width - 2 * Self.textInset, 0)
        let detailHeight = detailField.attributedStringValue.boundingRect(
            with: CGSize(width: inner, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height.rounded(.up)
        let slot = Self.glyphSlot
        let height = 2 * Self.verticalInset + slot + Self.titleGap + Self.titleHeight + Self.detailGap + detailHeight
        card.frame = CGRect(x: ((bounds.width - width) / 2).rounded(), y: ((bounds.height - height) / 2).rounded(), width: width, height: height)
        let top = height - Self.verticalInset - slot
        glyph.frame = CGRect(x: (width - slot) / 2, y: top, width: slot, height: slot)
        titleField.frame = CGRect(x: Self.textInset, y: top - Self.titleGap - Self.titleHeight, width: inner, height: Self.titleHeight)
        detailField.frame = CGRect(x: Self.textInset, y: Self.verticalInset, width: inner, height: detailHeight)
    }

    /// Dims the conversation and draws the dashed destination edge.
    override public func draw(_ dirtyRect: NSRect) {
        inks.scrim.setFill()
        bounds.fill()
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let edge = CGMutablePath()
        edge.addRoundedRect(in: bounds.insetBy(dx: Self.edgeInset, dy: Self.edgeInset), cornerWidth: Self.edgeRadius, cornerHeight: Self.edgeRadius)
        context.addPath(edge)
        context.setLineWidth(Self.edgeWidth)
        context.setLineDash(phase: 0, lengths: Self.dashes)
        context.setStrokeColor((accepts ? inks.accepted : inks.refused).cgColor)
        context.strokePath()
    }
}

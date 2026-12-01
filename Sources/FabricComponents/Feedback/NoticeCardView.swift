public import AppKit

/// The resolved tones for a warning or informational account card in its current appearance.
package struct NoticeCardLook {
    /// The tinted surface over its host card.
    package let fill: NSColor
    /// The warning or information symbol's ink.
    package let symbol: NSColor
    /// The title and body ink.
    package let text: NSColor
    /// The secondary ink when the card includes a quotation.
    package let quote: NSColor
    /// The additional edge in increased contrast.
    package let edge: NSColor?

    /// The host resolves the roles for the current appearance and contrast setting.
    package init(fill: NSColor, symbol: NSColor, text: NSColor, quote: NSColor, edge: NSColor?) {
        self.fill = fill
        self.symbol = symbol
        self.text = text
        self.quote = quote
        self.edge = edge
    }
}

/// The C37 warning or information card for account status and Settings.
open class NoticeCardView: NSView {
    /// C37's ink column and symbol point size.
    nonisolated package static let glyphSize: CGFloat = 20
    /// The continuous corner radius of the card.
    package static let radius: CGFloat = 12

    /// C37's spacing used by its wide and narrow forms.
    private enum Metrics {
        /// Initial width before receiving a host proposal.
        static let initialWidth: CGFloat = 640
        /// Initial height before fitting to copy.
        static let initialHeight: CGFloat = 80
        /// The top, bottom and trailing padding, and the space from symbol to text.
        static let inset: CGFloat = 12
        /// The symbol column's leading margin.
        static let leading: CGFloat = 14
        /// Minimum remaining text measure.
        static let minimumTextWidth: CGFloat = 40
        /// The space reserved for a close button.
        static let closeReserve: CGFloat = 36
        /// The close button's distance from the top and trailing edges.
        static let closeInset: CGFloat = 8
        /// The close control's measured hit area.
        static let closeSide: CGFloat = 20
        /// Vertical separation between the text fields.
        static let lineGap: CGFloat = 2
        /// Separation between the card's action controls.
        static let actionGap: CGFloat = 8
        /// The separation below the text before a stacked action row.
        static let stackedGap: CGFloat = 10
    }

    /// The decorative symbol.
    package let glyph = NSImageView()
    /// The title, limited to two visible lines.
    package let headingLabel: NSTextField
    /// The explanation, limited to three visible lines.
    package let bodyLabel: NSTextField
    /// The server's quotation, limited to two visible lines.
    package let quoteLabel: NSTextField?
    /// The whole plain administrator contact as selectable native text.
    package let administratorLabel: NSTextField?
    /// The last status line when other notices are active.
    package let additionalNoticesLabel: NSTextField?

    /// Text fields in visual and accessibility reading order.
    private var textLabels: [NSTextField] {
        [headingLabel, bodyLabel] + [quoteLabel, administratorLabel, additionalNoticesLabel].compactMap { $0 }
    }
    /// The controls in reading order, with the primary remedy last.
    package let actionControls: [NSButton]
    /// The optional independent dismissal.
    package let closeControl: NSButton?
    /// Drawing bounds of the symbol at its native point size.
    private let glyphInk: CGRect?
    /// The height of a capital letter in the title's actual font.
    private let titleCapHeight: CGFloat
    /// Reads current surface colours.
    private let look: (NSAppearance) -> NoticeCardLook
    /// Lays out the edge using the platform's current shape implementation.
    private let placeEdge: (CGRect, CGFloat, NSColor?) -> Void
    /// The offered handlers, paired by control identity.
    private let invoke: [ObjectIdentifier: () -> Void]
    /// The optional one-time announcement, released as soon as it is made.
    private var announce: ((String, NSView) -> Void)?

    /// Creates the card from resolved copy, a symbol and the current actions.
    package init(
        title: NSAttributedString, body: NSAttributedString, quote: NSAttributedString?,
        administrator: NSAttributedString? = nil, additionalNotices: NSAttributedString? = nil,
        image: NSImage?, glyphInk: CGRect?, titleCapHeight: CGFloat,
        actions: [(NSButton, () -> Void)], close: (NSButton, () -> Void)?,
        look: @escaping (NSAppearance) -> NoticeCardLook,
        edgeLayer: CALayer, placeEdge: @escaping (CGRect, CGFloat, NSColor?) -> Void,
        announce: ((String, NSView) -> Void)? = nil
    ) {
        headingLabel = Self.label(title, lines: 2)
        bodyLabel = Self.label(body, lines: 3)
        quoteLabel = quote.map { Self.label($0, lines: 2) }
        administratorLabel = administrator.map { Self.label($0, lines: 0, selectable: true) }
        additionalNoticesLabel = additionalNotices.map { Self.label($0, lines: 2) }
        actionControls = actions.map(\.0)
        closeControl = close?.0
        self.glyphInk = glyphInk
        self.titleCapHeight = titleCapHeight
        self.look = look
        self.placeEdge = placeEdge
        self.announce = announce
        invoke = Dictionary(uniqueKeysWithValues: (actions + [close].compactMap { $0 }).map { (ObjectIdentifier($0.0), $0.1) })
        super.init(frame: CGRect(x: 0, y: 0, width: Metrics.initialWidth, height: Metrics.initialHeight))
        wantsLayer = true
        layer?.cornerRadius = Self.radius
        layer?.cornerCurve = .continuous
        layer?.addSublayer(edgeLayer)
        glyph.image = image
        glyph.imageScaling = .scaleNone
        glyph.setAccessibilityElement(false)
        glyph.cell?.setAccessibilityElement(false)
        addSubview(glyph)
        textLabels.forEach { addSubview($0) }
        for control in actionControls + [closeControl].compactMap({ $0 }) {
            control.target = self
            control.action = #selector(activate(_:))
            control.keyEquivalent = ""
            addSubview(control)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(title.string)
        paint()
    }

    /// Cards require a resolved presentation.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Top-left measured coordinates.
    override public var isFlipped: Bool {
        true
    }

    /// Speaks a new account card only once, after it joins a window.
    override public func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow != nil, let announce else { return }
        self.announce = nil
        announce(headingLabel.stringValue, self)
    }

    /// A wrapping text field that maintains the supplied fonts and paragraph spacing.
    private static func label(_ text: NSAttributedString, lines: Int, selectable: Bool = false) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text.string)
        label.attributedStringValue = text
        label.alignment = .natural
        label.maximumNumberOfLines = lines
        label.isSelectable = selectable
        label.lineBreakMode = .byWordWrapping
        return label
    }

    /// Dispatches the exact remedy or dismissal offered by this card.
    @objc private func activate(_ sender: NSButton) {
        invoke[ObjectIdentifier(sender)]?()
    }

    /// Below this width the buttons move under the text (`bannerButtonsMoveUnderTheTextWhenNarrow`).
    package static let narrowWidth: CGFloat = 560

    /// Whether the buttons sit under the text at the current width.
    package var buttonsUnderText: Bool {
        bounds.width < Self.narrowWidth
    }

    /// The banner's height for its width.
    package func fittedHeight(forWidth width: CGFloat) -> CGFloat {
        setFrameSize(NSSize(width: width, height: frame.height))
        layoutSubtreeIfNeeded()
        layout()
        return contentBottom + Metrics.inset
    }

    /// The lowest point of the content, from the last layout.
    private var contentBottom: CGFloat = 0

    /// Lays out 12 pt top and bottom, 14 pt leading, 12 pt trailing (36 pt with a close button), the glyph, 12 pt,
    /// then the text column; buttons trailing beside the text, or under it when narrow. The glyph draws at its own
    /// size, never scaled into a box, its ink centred in the 20 pt column with its top on the title's cap height.
    override public func layout() {
        super.layout()
        let leading = Metrics.leading, trailing = closeControl == nil ? Metrics.inset : Metrics.closeReserve, top = Metrics.inset
        let glyphSide = Self.glyphSize
        let textX = leading + glyphSide + Metrics.inset
        let buttonsWidth = actionControls.map(\.frame.width).reduce(0, +) + CGFloat(max(0, actionControls.count - 1)) * Metrics.actionGap
        let besideText = !buttonsUnderText && !actionControls.isEmpty
        let textWidth = max(Metrics.minimumTextWidth, bounds.width - textX - trailing - (besideText ? buttonsWidth + Metrics.inset : 0))
        var y = top
        for label in textLabels {
            // An empty line takes no height and no gap: a banner with no body ends at its title (C37's 10 pt to its
            // button), not a blank line lower.
            guard !label.attributedStringValue.string.isEmpty || label === headingLabel else {
                label.frame = CGRect(x: textX, y: y, width: textWidth, height: 0)
                continue
            }
            let size = label.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude))
            label.frame = CGRect(x: textX, y: y, width: textWidth, height: size.height.rounded(.up))
            y += size.height.rounded(.up) + Metrics.lineGap
        }
        let textBottom = y - Metrics.lineGap
        let imageSize = glyph.image?.size ?? CGSize(width: glyphSide, height: glyphSide)
        let ink = glyphInk ?? CGRect(origin: .zero, size: imageSize)
        let capTop = headingLabel.frame.minY + headingLabel.firstBaselineOffsetFromTop - titleCapHeight
        glyph.frame = CGRect(
            x: leading + (glyphSide - ink.width) / 2 - ink.minX, y: capTop - (imageSize.height - ink.maxY),
            width: imageSize.width, height: imageSize.height)
        var x = bounds.width - trailing - buttonsWidth
        let buttonY: CGFloat
        if besideText {
            let height = actionControls.map(\.frame.height).max() ?? 0
            buttonY = ((top + textBottom) / 2 - height / 2).rounded()
        } else {
            buttonY = textBottom + Metrics.stackedGap
        }
        for button in actionControls {
            button.frame.origin = CGPoint(x: x, y: buttonY)
            x += button.frame.width + Metrics.actionGap
        }
        contentBottom = max(textBottom, actionControls.map(\.frame.maxY).max() ?? textBottom)
        let closeY = besideText ? (((top + textBottom) - Metrics.closeSide) / 2).rounded() : Metrics.closeInset
        closeControl?.frame = CGRect(
            x: bounds.width - Metrics.closeInset - Metrics.closeSide, y: closeY, width: Metrics.closeSide, height: Metrics.closeSide)
        paint()
    }

    /// Re-resolves colours.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// Applies current colours without replacing the component or its actions.
    private func paint() {
        let style = look(effectiveAppearance)
        layer?.backgroundColor = style.fill.cgColor
        placeEdge(bounds, Self.radius, style.edge)
        glyph.contentTintColor = style.symbol
        Self.recolour(headingLabel, style.text)
        Self.recolour(bodyLabel, style.text)
        for label in [quoteLabel, administratorLabel, additionalNoticesLabel].compactMap({ $0 }) {
            Self.recolour(label, style.quote)
        }
    }

    /// Updates only colour, preserving the measured fonts and paragraph style.
    private static func recolour(_ label: NSTextField, _ colour: NSColor) {
        let text = NSMutableAttributedString(attributedString: label.attributedStringValue)
        guard text.length > 0 else { return }
        let oldInk = (try? AttributedString(text, including: \.appKit))?.runs.first?.foregroundColor
        guard oldInk != colour else { return }
        text.addAttribute(.foregroundColor, value: colour, range: NSRange(location: 0, length: text.length))
        label.attributedStringValue = text
    }
}

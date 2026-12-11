package import AppKit

/// The quick-filter row (Q17): 28 pt chips, 12 pt from the leading edge, 8 pt apart and 8 pt above and below. A group of
/// buttons to VoiceOver.
package final class SearchSuggestionChipRow<Filter: Equatable>: NSView {
    /// Quick-filter row insets and wrapping gaps.
    private enum Geometry {
        /// Leading and trailing space.
        static var edge: CGFloat { 12 }
        /// Space between chips and at the top and bottom.
        static var gap: CGFloat { 8 }
        /// The height of every quick-filter chip.
        static var height: CGFloat { 28 }
    }

    /// The chips, in order.
    package let chipViews: [SearchSuggestionChip<Filter>]
    /// The quick filters the chips show, in order.
    package var chips: [Filter] {
        chipViews.map(\.chip)
    }
    /// Called when a chip is clicked.
    package var clicked: (Filter) -> Void = { _ in }
    /// The chip the keyboard is on.
    package var selected: Int? {
        didSet {
            showSelection()
        }
    }

    /// Marks the chip the keyboard is on.
    private func showSelection() {
        for (index, chip) in chipViews.enumerated() {
            chip.selected = index == selected
        }
    }

    /// A row of `chips`.
    package init(chips: [SearchSuggestionChip<Filter>], accessibilityLabel: String) {
        chipViews = chips
        super.init(frame: CGRect(x: 0, y: 0, width: SearchPanelMetrics.minimumWidth, height: SearchPanelMetrics.chipRowHeight))
        for chip in chipViews {
            let filter = chip.chip
            chip.pressed = { [weak self] in self?.clicked(filter) }
            addSubview(chip)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(accessibilityLabel)
    }

    /// Rows are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The row's width with every chip in one line.
    package var neededWidth: CGFloat {
        chipViews.reduce(Geometry.edge) { $0 + $1.fittingWidth + Geometry.gap } - Geometry.gap + Geometry.edge
    }

    /// The chips' frames in a row `width` wide: in one line where they fit, else wrapped onto the next line, 8 pt apart.
    package func chipFrames(width: CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        var x = Geometry.edge
        var y = Geometry.gap
        for chip in chipViews {
            let chipWidth = chip.fittingWidth
            if x > Geometry.edge, x + chipWidth > width - Geometry.edge {
                x = Geometry.edge
                y += Geometry.height + Geometry.gap
            }
            frames.append(CGRect(x: x, y: y, width: chipWidth, height: Geometry.height))
            x += chipWidth + Geometry.gap
        }
        return frames
    }

    /// The row's height in a row `width` wide: its lines of chips and 8 pt above and below.
    package func height(forWidth width: CGFloat) -> CGFloat {
        (chipFrames(width: width).last?.maxY ?? Geometry.height) + Geometry.gap
    }

    /// Places the chips.
    override package func layout() {
        super.layout()
        for (chip, frame) in zip(chipViews, chipFrames(width: bounds.width)) {
            chip.frame = frame
        }
    }
}

/// One quick-filter chip as Slack draws it (`search/008`): 28 pt tall, a 12 pt symbol, 6 pt, the words in 12.5 pt
/// regular, on a 1 pt `hairline` outline, radius 6; "More" is a 28 pt square with `plus`. The keyboard's chip is the
/// selected bar's blue with white ink.
package final class SearchSuggestionChip<Filter>: NSView {
    /// Quick-filter size and spacing from the suggestions panel.
    private enum Geometry {
        /// The quick filter's height and symbol-only width.
        static var side: CGFloat { 28 }
        /// The border at rest.
        static var line: CGFloat { 1 }
        /// The chip's corner radius.
        static var radius: CGFloat { 6 }
        /// The symbol box.
        static var symbol: CGFloat { 14 }
        /// The text chip's horizontal padding.
        static var inset: CGFloat { 10 }
        /// The gap from symbol to title.
        static var gap: CGFloat { 6 }
    }

    /// The chip.
    package let chip: Filter
    /// The symbol.
    private let glyph = SearchSuggestionGlyph()
    /// The words.
    private let words: NSTextField
    /// Whether the action is represented by its symbol alone.
    private let symbolOnly: Bool
    /// The search roles for the current appearance.
    private let palette: @MainActor () -> SearchSuggestionPalette
    /// Called when clicked.
    package var pressed: () -> Void = {}
    /// An applied clause survives pointer exit and keyboard navigation.
    package var applied = false {
        didSet {
            guard oldValue != applied else { return }
            setAccessibilityValue(applied ? 1 : 0)
            refreshColours()
        }
    }
    package var hovered = false {
        didSet { if oldValue != hovered { refreshColours() } }
    }

    /// Whether the keyboard is on it.
    package var selected = false {
        didSet { refreshColours() }
    }

    /// The chip of `chip`.
    package init(_ chip: Filter, title: String, image: NSImage?, font: NSFont, symbolOnly: Bool, palette: @escaping @MainActor () -> SearchSuggestionPalette) {
        self.chip = chip
        self.symbolOnly = symbolOnly
        self.palette = palette
        words = suggestionLabel(font)
        super.init(frame: CGRect(x: 0, y: 0, width: Geometry.side, height: Geometry.side))
        wantsLayer = true
        layer?.cornerRadius = Geometry.radius
        layer?.borderWidth = Geometry.line
        glyph.image = image
        words.stringValue = title
        words.isHidden = symbolOnly
        addSubview(glyph)
        addSubview(words)
        setAccessibilityElement(true)
        setAccessibilityRole(symbolOnly ? .button : .checkBox)
        if !symbolOnly { setAccessibilityValue(0) }
        setAccessibilityLabel(title)
        toolTip = symbolOnly ? title : nil
        refreshColours()
    }

    /// Chips are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The width the chip needs.
    package var fittingWidth: CGFloat {
        guard !symbolOnly else {
            return Geometry.side
        }
        words.sizeToFit()
        return Geometry.inset * 2 + Geometry.symbol + Geometry.gap + ceil(words.frame.width)
    }

    /// Places the symbol and the words.
    override package func layout() {
        super.layout()
        let centre = (Geometry.side - Geometry.symbol) / 2
        glyph.frame = CGRect(x: symbolOnly ? centre : Geometry.inset, y: centre, width: Geometry.symbol, height: Geometry.symbol)
        guard !symbolOnly else { return }
        words.sizeToFit()
        words.frame = CGRect(x: glyph.frame.maxX + Geometry.gap, y: ((bounds.height - words.frame.height) / 2).rounded(), width: words.frame.width, height: words.frame.height)
    }

    /// The outline, fill and ink.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let colors = palette()
            layer?.borderColor = selected ? colors.link.cgColor : applied ? CGColor.clear : colors.edge.cgColor
            let fill = applied ? colors.selection : hovered || selected ? colors.tile : .clear
            layer?.backgroundColor = fill.cgColor
            let ink = applied ? colors.selectedInk : colors.body
            glyph.contentTintColor = ink
            words.textColor = ink
        }
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// The words and the symbol are the chip's, not targets of their own.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// A click writes the chip's clause.
    override package func mouseDown(with event: NSEvent) {
        pressed()
    }

    /// An Accessibility press acts as a click does.
    override package func accessibilityPerformPress() -> Bool {
        pressed()
        return true
    }
}


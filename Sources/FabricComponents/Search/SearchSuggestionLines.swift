public import AppKit

/// Geometry for section headings, notices and keyboard hints in the suggestions panel.
private enum SearchSuggestionLineMetrics {
    /// The heading's label height.
    static let headerLabelHeight: CGFloat = 16
    /// The heading's label top.
    static let headerLabelTop: CGFloat = 8
    /// Leading inset of the notice symbol.
    static let noticeGlyphInset: CGFloat = 14
    /// The notice symbol's box.
    static let noticeGlyphSide: CGFloat = 16
    /// Leading inset for the notice text.
    static let noticeTextInset: CGFloat = 42
    /// The single line of notice copy.
    static let noticeTextHeight: CGFloat = 18
    /// The rule above the hints.
    static let footerRule: CGFloat = 1
    /// The hint keycap's size.
    static let keySize = CGSize(width: 21, height: 20)
    /// The hint keycap's glyph side.
    static let keyGlyph: CGFloat = 13
    /// The hint keycap's corner radius.
    static let keyRadius: CGFloat = 4
    /// The gap between keycaps.
    static let keyGap: CGFloat = 4
    /// The gap between the keycaps and their words.
    static let wordsGap: CGFloat = 6
    /// The gap between hint groups.
    static let hintGap: CGFloat = 10
    /// The words' line height.
    static let wordsHeight: CGFloat = 16
    /// The padding a label keeps before its words.
    static let labelPadding: CGFloat = 2
}

/// A section header in the meta ink, with the space under it; Recent Searches has "Clear" trailing in `link`. A heading
/// that follows other rows has a faint rule above it.
open class SearchSuggestionHeader: NSView {
    /// The title.
    private let title: NSTextField
    /// The rule above a heading that follows other rows.
    private let rule = NSView()
    /// Whether the heading follows other rows, so the rule shows.
    package var ruled = false {
        didSet {
            rule.isHidden = !ruled
            setFrameSize(NSSize(width: frame.width, height: height))
            needsLayout = true
        }
    }
    /// The heading's height with its rule.
    package var height: CGFloat {
        SearchPanelMetrics.headerHeight + (ruled ? SearchPanelMetrics.headingRule.above + 1 + SearchPanelMetrics.headingRule.below : 0)
    }
    /// The search roles for the current appearance.
    private let palette: @MainActor () -> SearchSuggestionPalette
    /// "Clear", for Recent Searches.
    package let clearLink: SearchSuggestionLink?
    /// Called when Clear is clicked.
    package var clear: () -> Void = {}

    /// The header of `header`.
    package init(title: String, actionTitle: String?, font: NSFont, palette: @escaping @MainActor () -> SearchSuggestionPalette) {
        self.title = suggestionLabel(font)
        self.palette = palette
        clearLink = actionTitle.map { SearchSuggestionLink(title: $0, font: font, palette: palette) }
        super.init(frame: CGRect(x: 0, y: 0, width: SearchPanelMetrics.minimumWidth, height: SearchPanelMetrics.headerHeight))
        self.title.stringValue = title
        rule.wantsLayer = true
        rule.isHidden = true
        addSubview(rule)
        addSubview(self.title)
        if let clearLink {
            clearLink.pressed = { [weak self] in self?.clear() }
            addSubview(clearLink)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(title)
        refreshColours()
    }

    /// Headers are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override public var isFlipped: Bool {
        true
    }

    /// Places the title and Clear.
    override public func layout() {
        super.layout()
        let top = ruled ? SearchPanelMetrics.headingRule.above + 1 + SearchPanelMetrics.headingRule.below : 0
        rule.frame = CGRect(x: 0, y: SearchPanelMetrics.headingRule.above, width: bounds.width, height: 1)
        let inset = SearchPanelMetrics.rowInset - SearchSuggestionLineMetrics.labelPadding
        let labelTop = top + SearchSuggestionLineMetrics.headerLabelTop
        title.frame = CGRect(x: inset, y: labelTop, width: max(bounds.width / 2, 0), height: SearchSuggestionLineMetrics.headerLabelHeight)
        if let clearLink {
            let size = clearLink.fittingSize
            clearLink.frame = CGRect(
                x: bounds.width - inset - size.width, y: labelTop + (SearchSuggestionLineMetrics.headerLabelHeight - size.height) / 2, width: size.width,
                height: size.height)
        }
    }

    /// The title's ink.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let colors = palette()
            title.textColor = colors.heading
            rule.layer?.backgroundColor = colors.edge.cgColor
        }
    }

    /// Colours follow the appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }
}

/// A one-line notice (S7, S8, S9): `exclamationmark.circle` and the sentence in `metaText`, never selectable.
open class SearchSuggestionNotice: NSView {
    /// The symbol.
    private let glyph = SearchSuggestionGlyph()
    /// The sentence.
    package let words: NSTextField
    /// The search roles for the current appearance.
    private let palette: @MainActor () -> SearchSuggestionPalette

    /// The view of `notice`.
    package init(title: String, image: NSImage?, font: NSFont, palette: @escaping @MainActor () -> SearchSuggestionPalette) {
        words = suggestionLabel(font)
        self.palette = palette
        super.init(frame: CGRect(x: 0, y: 0, width: SearchPanelMetrics.minimumWidth, height: SearchPanelMetrics.rowHeight))
        glyph.image = image
        words.stringValue = title
        addSubview(glyph)
        addSubview(words)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(words.stringValue)
        refreshColours()
    }

    /// Notices are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override public var isFlipped: Bool {
        true
    }

    /// Places the symbol and the sentence.
    override public func layout() {
        super.layout()
        let metrics = SearchSuggestionLineMetrics.self
        let centre = bounds.height / 2
        glyph.frame = CGRect(x: metrics.noticeGlyphInset, y: centre - metrics.noticeGlyphSide / 2, width: metrics.noticeGlyphSide, height: metrics.noticeGlyphSide)
        words.frame = CGRect(x: metrics.noticeTextInset, y: centre - metrics.noticeTextHeight / 2, width: max(bounds.width - metrics.noticeTextInset - SearchPanelMetrics.fieldInset, 0), height: metrics.noticeTextHeight)
    }

    /// The ink.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let colors = palette()
            glyph.contentTintColor = colors.meta
            words.textColor = colors.meta
        }
    }

    /// Colours follow the appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }
}

/// The key-hint footer, as Slack's: each key a keycap with a glyph or a symbol, then its words, over a rule.
package final class SearchSuggestionFooter: NSView {
    /// A hint's key: Slack's glyph, or a symbol in the key font.
    package enum Key {
        /// A glyph drawn in the keycap's ink, named for tests and VoiceOver.
        case glyph(NSImage, String)
        /// A symbol.
        case text(String)
    }

    /// One keycap.
    private final class SearchSuggestionKeycap: NSView {
        /// The key.
        let key: Key
        /// The glyph or symbol.
        private let mark = NSImageView()
        /// The symbol.
        private let label: NSTextField

        /// A keycap of `key`.
        init(_ key: Key, font: NSFont) {
            self.key = key
            label = suggestionLabel(font)
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = SearchSuggestionLineMetrics.keyRadius
            switch key {
            case .glyph(let image, _): mark.image = image
            case .text(let text):
                label.stringValue = text
                label.alignment = .center
            }
            addSubview(mark)
            addSubview(label)
        }

        /// Keycaps are built in code only.
        required init?(coder: NSCoder) { nil }

        /// Top-left coordinates.
        override var isFlipped: Bool { true }

        /// The words of the key.
        var words: String {
            switch key {
            case .glyph(_, let name): name
            case .text(let text): text
            }
        }

        /// The glyph centred, the symbol across the cap.
        override func layout() {
            super.layout()
            let side = SearchSuggestionLineMetrics.keyGlyph
            mark.frame = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - 1 - side) / 2, width: side, height: side)
            label.frame = bounds
        }

        /// The cap's fill, its lower edge and the mark's ink.
        func colour(fill: NSColor, edge: NSColor, ink: NSColor) {
            layer?.backgroundColor = fill.cgColor
            mark.contentTintColor = ink
            label.textColor = ink
            if layer?.sublayers?.first(where: { $0.name == "edge" }) == nil {
                let line = CALayer()
                line.name = "edge"
                layer?.addSublayer(line)
            }
            let line = layer?.sublayers?.first { $0.name == "edge" }
            line?.backgroundColor = edge.cgColor
            line?.frame = CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)
            layer?.masksToBounds = true
        }
    }

    /// The keycaps and words, in order.
    private var parts: [(caps: [SearchSuggestionKeycap], words: NSTextField)] = []
    /// The search roles for the current appearance.
    private let palette: @MainActor () -> SearchSuggestionPalette
    /// The rule along the top.
    private let rule = NSView()

    /// A footer of `hints`.
    package init(hints: [([Key], String)], keyFont: NSFont, labelFont: NSFont, palette: @escaping @MainActor () -> SearchSuggestionPalette) {
        self.palette = palette
        super.init(frame: CGRect(x: 0, y: 0, width: SearchPanelMetrics.minimumWidth, height: SearchSuggestionsSurface.footerHeight))
        wantsLayer = true
        rule.wantsLayer = true
        addSubview(rule)
        for (keys, text) in hints {
            let caps = keys.map { key -> SearchSuggestionKeycap in
                let cap = SearchSuggestionKeycap(key, font: keyFont)
                addSubview(cap)
                return cap
            }
            let words = suggestionLabel(labelFont)
            words.stringValue = text
            addSubview(words)
            parts.append((caps, words))
        }
        setAccessibilityElement(false)
        refreshColours()
    }

    /// Footers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The hints' words, in order (tests).
    package var hints: [String] {
        parts.map { ($0.caps.map(\.words) + [$0.words.stringValue]).joined(separator: " ") }
    }

    /// Places the keycaps and words.
    override package func layout() {
        super.layout()
        let metrics = SearchSuggestionLineMetrics.self
        rule.frame = CGRect(x: 0, y: 0, width: bounds.width, height: metrics.footerRule)
        var x = SearchPanelMetrics.rowInset
        let size = metrics.keySize
        let middle = metrics.footerRule + (bounds.height - metrics.footerRule) / 2
        for (caps, words) in parts {
            for cap in caps {
                cap.frame = CGRect(x: x, y: middle - size.height / 2, width: size.width, height: size.height)
                x += size.width + metrics.keyGap
            }
            x += metrics.wordsGap - metrics.keyGap
            let width = ceil(words.fittingSize.width)
            words.frame = CGRect(x: x - metrics.labelPadding, y: middle - metrics.wordsHeight / 2, width: width, height: metrics.wordsHeight)
            x += width + metrics.hintGap
        }
        refreshColours()
    }

    /// The keycaps', words' and rule's colours.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let colors = palette()
            rule.layer?.backgroundColor = colors.edge.cgColor
            for (caps, words) in parts {
                for cap in caps {
                    cap.colour(fill: colors.keycap, edge: colors.edge, ink: colors.name)
                }
                words.textColor = colors.hint
            }
        }
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }
}

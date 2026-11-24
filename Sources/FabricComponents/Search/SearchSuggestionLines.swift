public import AppKit

/// Geometry for section headings, notices and keyboard hints in the suggestions panel.
private enum SearchSuggestionLineMetrics {
    /// The heading's label height.
    static let headerLabelHeight: CGFloat = 16
    /// The heading's optical baseline adjustment.
    static let headerBaselineOffset: CGFloat = 1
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
    /// The hint keycap's side.
    static let keySide: CGFloat = 16
    /// The hint keycap's corner radius.
    static let keyRadius: CGFloat = 4
    /// The gap beside a keycap.
    static let keyGap: CGFloat = 3
    /// The gap between hint groups.
    static let hintGap: CGFloat = 14
}

/// A section header: 12 pt Semibold `metaText`, 24 pt tall; Recent Searches has "Clear" trailing in 12 pt Semibold `link`.
open class SearchSuggestionHeader: NSView {
    /// The title.
    private let title: NSTextField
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
        title.frame = CGRect(x: SearchPanelMetrics.fieldInset, y: (bounds.height - SearchSuggestionLineMetrics.headerLabelHeight) / 2 + SearchSuggestionLineMetrics.headerBaselineOffset, width: max(bounds.width / 2, 0), height: SearchSuggestionLineMetrics.headerLabelHeight)
        if let clearLink {
            let size = clearLink.fittingSize
            clearLink.frame = CGRect(x: bounds.width - SearchPanelMetrics.fieldInset - size.width, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        }
    }

    /// The title's ink.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let colors = palette()
            title.textColor = colors.meta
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

/// The key-hint footer, 28 pt: `↑` `↓` "Select", `↩` "Open", `⇥` "Complete", each key a 16 pt `tileFill` keycap with 11
/// pt Semibold `metaText`, the words 11.5 pt `metaText`, over a `hairline` rule.
package final class SearchSuggestionFooter: NSView {
    /// The keycaps and words, in order.
    private var parts: [(caps: [NSTextField], words: NSTextField)] = []
    /// The search roles for the current appearance.
    private let palette: @MainActor () -> SearchSuggestionPalette
    /// The rule along the top.
    private let rule = NSView()

    /// A footer.
    package init(hints: [([String], String)], keyFont: NSFont, labelFont: NSFont, palette: @escaping @MainActor () -> SearchSuggestionPalette) {
        self.palette = palette
        super.init(frame: CGRect(x: 0, y: 0, width: SearchPanelMetrics.minimumWidth, height: SearchSuggestionsSurface.footerHeight))
        wantsLayer = true
        rule.wantsLayer = true
        addSubview(rule)
        for (keys, text) in hints {
            let caps = keys.map { key -> NSTextField in
                let cap = suggestionLabel(keyFont)
                cap.stringValue = key
                cap.alignment = .center
                cap.wantsLayer = true
                cap.layer?.cornerRadius = SearchSuggestionLineMetrics.keyRadius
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
        parts.map { ($0.caps.map(\.stringValue) + [$0.words.stringValue]).joined(separator: " ") }
    }

    /// Places the keycaps and words.
    override package func layout() {
        super.layout()
        rule.frame = CGRect(x: 0, y: 0, width: bounds.width, height: SearchSuggestionLineMetrics.footerRule)
        var x = SearchPanelMetrics.fieldInset
        let side = SearchSuggestionLineMetrics.keySide
        let gap = SearchSuggestionLineMetrics.keyGap
        let y = (bounds.height - side) / 2
        for (caps, words) in parts {
            for cap in caps {
                cap.frame = CGRect(x: x, y: y, width: side, height: side)
                x += side + gap
            }
            x += gap
            words.sizeToFit()
            words.frame = CGRect(x: x, y: (bounds.height - words.frame.height) / 2, width: words.frame.width, height: words.frame.height)
            x += words.frame.width + SearchSuggestionLineMetrics.hintGap
        }
    }

    /// The keycaps', words' and rule's colours.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let colors = palette()
            rule.layer?.backgroundColor = colors.edge.cgColor
            for (caps, words) in parts {
                for cap in caps {
                    cap.layer?.backgroundColor = colors.tile.cgColor
                    cap.textColor = colors.meta
                }
                words.textColor = colors.meta
            }
        }
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }
}

package import AppKit

/// A link of the panel ("Clear"): 12 pt Semibold `link`, a plain view, so the first click that only brings Fabric
/// forward never clears anything.
package final class SearchSuggestionLink: SearchSuggestionControl {
    private let words: NSTextField
    /// The search roles for the current appearance.
    private let palette: @MainActor () -> SearchSuggestionPalette

    /// A link reading `title`.
    package init(title: String, font: NSFont, palette: @escaping @MainActor () -> SearchSuggestionPalette) {
        words = suggestionLabel(font)
        self.palette = palette
        super.init(frame: .zero)
        words.stringValue = title
        addSubview(words)
        setAccessibilityElement(true)
        setAccessibilityRole(.link)
        setAccessibilityLabel(title)
        refreshColours()
    }

    /// The words' size.
    override package var fittingSize: NSSize {
        words.sizeToFit()
        return words.frame.size
    }

    /// Places the words.
    override package func layout() {
        super.layout()
        words.frame = bounds
    }

    /// The link's ink.
    override func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let colors = palette()
            words.textColor = held ? colors.body : colors.link
        }
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// The words are the link's.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// The hand over the link.
    override package func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

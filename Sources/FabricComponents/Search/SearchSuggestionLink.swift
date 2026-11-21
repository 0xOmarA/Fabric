package import AppKit

/// A link of the panel ("Clear"): 12 pt Semibold `link`, a plain view, so the first click that only brings Fabric
/// forward never clears anything.
package final class SearchSuggestionLink: NSView {
    /// The words.
    private let words: NSTextField
    /// The search roles for the current appearance.
    private let palette: @MainActor () -> SearchSuggestionPalette
    /// Called when clicked.
    package var pressed: () -> Void = {}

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

    /// Links are built in code only.
    package required init?(coder: NSCoder) {
        nil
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
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let colors = palette()
            words.textColor = colors.link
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

    /// A click acts.
    override package func mouseDown(with event: NSEvent) {
        pressed()
    }

    /// An Accessibility press acts as a click does.
    override package func accessibilityPerformPress() -> Bool {
        pressed()
        return true
    }
}

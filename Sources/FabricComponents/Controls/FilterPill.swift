public import AppKit

/// Slack's filter pill (the Files tab's All, Files and Media): a 28 pt outlined choice whose chosen state fills it.
nonisolated package enum FilterPillMetrics {
    /// The pill's height.
    package static let height: CGFloat = 28
    /// The corner radius.
    package static let radius: CGFloat = 4
    /// The inside edge.
    package static let edge: CGFloat = 1
    /// The words' inset inside the edge.
    package static let padding: CGFloat = 10
    /// Between neighbouring pills.
    package static let gap: CGFloat = 8
}

/// The colours of a filter pill in one state.
package struct FilterPillColours {
    /// The fill.
    package let fill: NSColor
    /// The inside edge.
    package let edge: NSColor
    /// The words.
    package let ink: NSColor

    /// The colours from their parts.
    package init(fill: NSColor, edge: NSColor, ink: NSColor) {
        self.fill = fill
        self.edge = edge
        self.ink = ink
    }
}

/// One choice of a row of filter pills, read by VoiceOver as a radio button.
package final class FilterPill: ActionButtonView {
    /// Whether this pill is the chosen one.
    package var isChosen = false {
        didSet {
            needsDisplay = true
            setAccessibilityValue(NSNumber(value: isChosen))
            cell?.setAccessibilityValue(NSNumber(value: isChosen))
        }
    }
    /// The words.
    private let words: String
    /// The words' font.
    private let wordsFont: NSFont
    /// Resolves the colours for the appearance and whether the pill is chosen.
    private let colours: (NSAppearance, Bool) -> FilterPillColours

    /// A pill titled `title`.
    package init(title: String, font: NSFont, colours: @escaping (NSAppearance, Bool) -> FilterPillColours) {
        words = title
        wordsFont = font
        self.colours = colours
        super.init(frame: .zero)
        isBordered = false
        self.title = ""
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(title)
        setAccessibilityValue(NSNumber(value: false))
        cell?.setAccessibilityRole(.radioButton)
        cell?.setAccessibilityLabel(title)
        cell?.setAccessibilityValue(NSNumber(value: false))
        frame.size = CGSize(width: fittingWidth, height: FilterPillMetrics.height)
    }

    /// Pills are built in code only.
    public required init?(coder: NSCoder) { nil }

    /// The width that holds the words and padding.
    package var fittingWidth: CGFloat {
        let measured = (words as NSString).size(withAttributes: [.font: wordsFont]).width
        return (measured + 2 * (FilterPillMetrics.padding + FilterPillMetrics.edge)).rounded(.up)
    }

    /// The pill's natural size.
    override public var intrinsicContentSize: NSSize {
        NSSize(width: fittingWidth, height: FilterPillMetrics.height)
    }

    /// Draws the fill, the inside edge and the centred words.
    override public func draw(_ dirtyRect: NSRect) {
        let palette = colours(effectiveAppearance, isChosen)
        let half = FilterPillMetrics.edge / 2
        let radius = FilterPillMetrics.radius
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: half, dy: half), xRadius: radius - half, yRadius: radius - half)
        palette.fill.setFill()
        shape.fill()
        palette.edge.setStroke()
        shape.lineWidth = FilterPillMetrics.edge
        shape.stroke()
        let attributes: [NSAttributedString.Key: Any] = [.font: wordsFont, .foregroundColor: palette.ink]
        let size = (words as NSString).size(withAttributes: attributes)
        let origin = CGPoint(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded())
        (words as NSString).draw(at: origin, withAttributes: attributes)
    }

    /// Draws again in the new appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// The keyboard focus follows the pill's corners.
    override public func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: FilterPillMetrics.radius, yRadius: FilterPillMetrics.radius).fill()
    }

    /// The focus ring covers the whole pill.
    override public var focusRingMaskBounds: NSRect { bounds }
}

package import AppKit

/// Slack's "Enter" keycap at the trailing end of the row Return would choose: the word on a rounded plate, with an
/// optional edge along the plate's bottom. Hidden from VoiceOver; the row says what Return does.
///
/// ```swift
/// let keycap = EnterKeycapView(title: L10n.composerSuggestionKeycap(), font: FabricFont.font(size: EnterKeycapView.standardSize, weight: .regular, design: .standard))
/// keycap.colours = (fill: plate, ink: text, edge: nil)
/// keycap.frame = CGRect(x: row.width - EnterKeycapView.trailing - keycap.width, y: 10, width: keycap.width, height: keycap.height)
/// ```
@MainActor
package final class EnterKeycapView: NSView {
    /// The mention list's text size.
    package static let standardSize: CGFloat = 13
    /// The mention list's height.
    package static let standardHeight: CGFloat = 20
    /// The keycap to its row's trailing edge.
    package static let trailing: CGFloat = 16
    /// The corner radius.
    private static let radius: CGFloat = 4

    /// The word.
    package var title: String {
        didSet { needsDisplay = true }
    }
    /// The plate, the word and the bottom edge, if any.
    package var colours: (fill: NSColor, ink: NSColor, edge: NSColor?) = (.clear, .labelColor, nil) {
        didSet { needsDisplay = true }
    }
    /// The word's font.
    private let font: NSFont
    /// The keycap's height.
    package let height: CGFloat
    /// The word's side padding.
    private let padding: CGFloat

    /// A keycap reading `title` in `font`, `height` tall, with `padding` either side of the word.
    package init(title: String, font: NSFont, height: CGFloat = EnterKeycapView.standardHeight, padding: CGFloat = 4) {
        self.title = title
        self.font = font
        self.height = height
        self.padding = padding
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) { nil }

    /// Drawn from the top.
    override package var isFlipped: Bool { true }

    /// The word's attributes.
    private var attributes: [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: colours.ink]
    }

    /// The keycap's width for its word.
    package var width: CGFloat {
        ceil((title as NSString).size(withAttributes: attributes).width) + 2 * padding
    }

    /// The plate, its bottom edge and the word centred on it.
    override package func draw(_ dirtyRect: NSRect) {
        let plate = NSBezierPath(roundedRect: bounds, xRadius: Self.radius, yRadius: Self.radius)
        if let edge = colours.edge {
            edge.setFill()
            plate.fill()
            colours.fill.setFill()
            NSBezierPath(roundedRect: bounds.offsetBy(dx: 0, dy: -1), xRadius: Self.radius, yRadius: Self.radius).fill()
        } else {
            colours.fill.setFill()
            plate.fill()
        }
        let words = NSAttributedString(string: title, attributes: attributes)
        let size = words.size()
        words.draw(at: NSPoint(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded()))
    }
}

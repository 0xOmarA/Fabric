package import AppKit

/// A popover card with a clipped content surface, a ring outside it and room for the soft shadow.
package final class CardPopoverFrame: NSView {
    /// The card's corner radius: Slack's 8 pt.
    package static let radius: CGFloat = 8
    /// The room round the card for its shadow.
    package static let margin: CGFloat = 24
    /// The ring's width outside the card's fill, as Slack's box-shadow ring.
    package static let ring: CGFloat = 1
    /// How much space this card reserves inside its panel for its outline and shadow.
    package let padding: CGFloat

    /// This card's corner radius, `radius` unless a host's panel is squarer.
    package var cornerRadius: CGFloat = CardPopoverFrame.radius {
        didSet {
            card.layer?.cornerRadius = cornerRadius
            needsLayout = true
        }
    }
    /// The content, filling the card.
    package private(set) var content: NSView
    /// The card: its fill, its edge, and the clip of the content to its corners.
    package let card = NSView()
    /// The card's ring, drawn outside its fill.
    private let edge = ComponentInsideEdgeLayer()
    /// Colors and the soft shadow for the current appearance.
    private let look: (NSAppearance) -> Look

    /// The appearance roles supplied by the host.
    package struct Look {
        /// Card fill.
        package let fill: NSColor
        /// The ring outside the fill.
        package let edge: NSColor
        /// The soft shadow, when the current appearance draws one.
        package let shadow: Shadow?

        /// Applies the visibility and ink of the current palette.
        package init(fill: NSColor, edge: NSColor, shadow: Shadow?) {
            self.fill = fill
            self.edge = edge
            self.shadow = shadow
        }
    }

    /// The measured soft shadow behind the card.
    package struct Shadow {
        /// Shadow color, including its opacity.
        package let ink: NSColor
        /// Radius used by Core Animation.
        package let radius: CGFloat
        /// Offset in layer coordinates.
        package let offset: CGSize

        /// Creates a shadow from the host's design tokens.
        package init(ink: NSColor, radius: CGFloat, offset: CGSize) {
            self.ink = ink
            self.radius = radius
            self.offset = offset
        }
    }

    /// A frame round `content`.
    package init(content: NSView, padding: CGFloat = CardPopoverFrame.margin, look: @escaping (NSAppearance) -> Look) {
        self.content = content
        self.look = look
        self.padding = padding
        content.translatesAutoresizingMaskIntoConstraints = true
        super.init(frame: CGRect(origin: .zero, size: Self.size(for: content.frame.size, padding: padding)))
        wantsLayer = true
        layer?.masksToBounds = false
        card.wantsLayer = true
        card.layer?.cornerRadius = Self.radius
        card.layer?.cornerCurve = .continuous
        card.layer?.masksToBounds = true
        card.addSubview(content)
        addSubview(card)
        layer?.addSublayer(edge)
    }

    /// Swaps menu pages within the existing card so its fill, border and shadow stay on screen.
    package func replaceContent(with view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = true
        view.frame = card.bounds
        card.replaceSubview(content, with: view)
        content = view
        needsLayout = true
    }

    /// Frames are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The frame's size for content of `size`.
    package static func size(for size: CGSize, padding: CGFloat = CardPopoverFrame.margin) -> CGSize {
        CGSize(width: size.width + 2 * padding, height: size.height + 2 * padding)
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// Places the card and its content inside the margin, and colours the card, its edge and its shadow.
    override package func layout() {
        super.layout()
        let rect = bounds.insetBy(dx: padding, dy: padding)
        card.frame = rect
        content.frame = card.bounds
        let palette = look(effectiveAppearance)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        card.layer?.backgroundColor = palette.fill.cgColor
        edge.placeEdge(in: rect.insetBy(dx: -Self.ring, dy: -Self.ring), radius: cornerRadius + Self.ring, width: Self.ring, colour: palette.edge.cgColor)
        if let soft = palette.shadow {
            layer?.shadowOpacity = 1
            layer?.shadowColor = soft.ink.cgColor
            layer?.shadowRadius = soft.radius
            layer?.shadowOffset = soft.offset
            layer?.shadowPath = ComponentShapes.continuousRoundedRect(rect, radius: cornerRadius)
        } else {
            layer?.shadowOpacity = 0
        }
        CATransaction.commit()
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}

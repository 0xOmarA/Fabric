package import AppKit

/// The measured C64 result-card surface shared by hits, attachments and loading cards.
@MainActor
package final class SearchResultPlateView: NSView {
    /// The precedence of a result card's appearance.
    package enum State: Equatable {
        /// The ordinary card fill and edge.
        case resting
        /// The pointer is over an unselected card.
        case hovered
        /// The current result; selection takes precedence over hover.
        case selected
        /// A press is held on the card and its release inside will act; it takes precedence over every other state.
        case pressed
    }

    /// Resolves the card's surface and edge for the requested state and appearance.
    package struct Look {
        /// The ordinary surface.
        package let fill: NSColor
        /// The optional hover or selection tint.
        package let tint: NSColor?
        /// The resting or focused edge.
        package let edge: NSColor

        /// The surface, its optional tint, and its edge, in drawing order.
        package init(fill: NSColor, tint: NSColor? = nil, edge: NSColor) {
            self.fill = fill
            self.tint = tint
            self.edge = edge
        }
    }

    /// The corner radius given by the result or attachment token.
    private let radius: CGFloat
    /// The ordinary border's width.
    private let stroke: CGFloat
    /// The selected border's width.
    private let selectedStroke: CGFloat
    /// Records a paint when the host is measuring frames.
    private let onDraw: () -> Void
    /// The appearance and state palette.
    private let looks: (NSAppearance, State) -> Look
    /// The state displayed by the plate's mounted content.
    package var state = State.resting {
        didSet {
            if state != oldValue {
                needsDisplay = true
            }
        }
    }

    /// A surface sized by its content's host and styled with the host's resolved roles.
    package init(radius: CGFloat, stroke: CGFloat, selectedStroke: CGFloat, onDraw: @escaping () -> Void = {},
                 looks: @escaping (NSAppearance, State) -> Look) {
        self.radius = radius
        self.stroke = stroke
        self.selectedStroke = selectedStroke
        self.onDraw = onDraw
        self.looks = looks
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        setAccessibilityElement(false)
    }

    /// Plates need an appearance source.
    package required init?(coder: NSCoder) { nil }

    /// The result border stays inside its own bounds in every state.
    override package func draw(_ dirtyRect: NSRect) {
        onDraw()
        let width = state == .selected ? selectedStroke : stroke
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: width / 2, dy: width / 2), xRadius: radius - width / 2, yRadius: radius - width / 2)
        let look = looks(effectiveAppearance, state)
        look.fill.setFill()
        path.fill()
        if let tint = look.tint {
            tint.setFill()
            path.fill()
        }
        look.edge.setStroke()
        path.lineWidth = width
        path.stroke()
    }

    /// The mounted card owns input over its background.
    override package func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Refreshes the plate when its surface changes appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

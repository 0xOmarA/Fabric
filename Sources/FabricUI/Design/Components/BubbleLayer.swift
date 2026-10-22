package import AppKit
package import QuartzCore

/// What a bubble draws (DESIGN.md C5): its side, tail, fill, selection and waiting state.
nonisolated package struct BubbleStyle: Sendable, Hashable {
    /// Whose message it is.
    package var side: BubbleSide
    /// Whether it carries the tail (from its run position).
    package var tail: BubbleTail
    /// How it is filled.
    package var variant: BubbleVariant
    /// Whether it is selected or pressed (darkened by `bubbleSelected`).
    package var selection: BubbleSelection
    /// Whether it has waited for the server for more than 2 s (`bubblePending`).
    package var waiting: BubbleWaiting
    /// The text size step.
    package var scale: TranscriptScale
    /// The layout direction (mirrors the tail).
    package var direction: LayoutDirection

    /// A style; the defaults are an unselected, settled bubble at the default scale, left to right.
    package init(
        side: BubbleSide, tail: BubbleTail, variant: BubbleVariant, selection: BubbleSelection = .unselected,
        waiting: BubbleWaiting = .settled, scale: TranscriptScale = .standard, direction: LayoutDirection = .leftToRight
    ) {
        self.side = side
        self.tail = tail
        self.variant = variant
        self.selection = selection
        self.waiting = waiting
        self.scale = scale
        self.direction = direction
    }
}

/// How a bubble is filled (DESIGN.md C5 variants).
nonisolated package enum BubbleVariant: Sendable, Hashable {
    /// An own bubble with the sent or plain gradient, at its two stops (`BubblePalette.stops`).
    case own(OwnBubbleKind, BubbleStops)
    /// Another's bubble in `bubbleReceived`.
    case received
    /// An outline only, 1 pt, for reply quotes.
    case stroked
    /// An image clipped to the shape, no insets, tail included.
    case media
    /// A file or link card: grey, whoever sent it.
    case card
    /// No bubble: emoji-only messages and stickers.
    case bare
}

/// Whether a bubble is selected or pressed.
nonisolated package enum BubbleSelection: Sendable, Hashable, CaseIterable {
    /// Not selected.
    case unselected
    /// Selected or pressed: darkened.
    case selected
}

/// Whether a bubble has waited long enough to show it.
nonisolated package enum BubbleWaiting: Sendable, Hashable, CaseIterable {
    /// Sent, received, or waiting for less than 2 s.
    case settled
    /// Waiting for more than 2 s [S12].
    case pending
}

/// The layers of one bubble (DESIGN.md C5): a `CAGradientLayer` fill masked by a `CAShapeLayer` of the bubble's
/// path, an edge stroke under Increase Contrast, a selection overlay, and the image of a media bubble. The text view
/// sits above it. Paths are cached by size, side, tail and scale.
///
/// ```swift
/// let bubble = BubbleLayer()
/// bubble.frame = bodyFrame
/// bubble.apply(style, appearance: DesignAppearance(view.effectiveAppearance), options: options.options)
/// ```
nonisolated package final class BubbleLayer: CALayer {
    /// The fill.
    package let fill = CAGradientLayer()
    /// The mask of the fill: the bubble's path.
    private let shape = CAShapeLayer()
    /// The edge under Increase Contrast, and the outline of a stroked bubble.
    package let edge = CAShapeLayer()
    /// The darkening of a selected bubble.
    package let selectionOverlay = CAShapeLayer()
    /// The image of a media bubble, clipped to the path.
    package let media = CALayer()
    /// The mask of the media image.
    private let mediaMask = CAShapeLayer()
    /// The style last applied.
    package private(set) var appliedStyle: BubbleStyle?
    /// The path of the last applied style, in the layer's coordinates.
    package private(set) var outline: CGPath?
    /// The cache key of `outline`.
    private var outlineKey: OutlineKey?

    /// An empty bubble; `apply` gives it a look.
    override package init() {
        super.init()
        setUp()
    }

    /// A copy made by Core Animation for its presentation tree.
    override package init(layer: Any) {
        super.init(layer: layer)
        setUp()
    }

    /// Bubbles are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Applies `style` drawn in `appearance` with `options`, without implicit animations, so scrolling never animates
    /// a recolour (DESIGN.md 2.7).
    package func apply(_ style: BubbleStyle, appearance: DesignAppearance, options: DisplayOptions) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        appliedStyle = style
        let path = cachedOutline(for: style)
        outline = path
        shape.path = path
        mediaMask.path = path
        edge.path = path
        selectionOverlay.path = path
        for layer in [fill, shape, media, mediaMask, edge, selectionOverlay] {
            layer.frame = bounds
        }
        applyFill(style, appearance: appearance)
        applyEdge(style, appearance: appearance, options: options)
        selectionOverlay.fillColor = FabricColor.resolved(.bubbleSelected, in: appearance).color.cgColor
        selectionOverlay.isHidden = style.selection == .unselected || style.variant == .bare
        opacity = Float(style.waiting == .pending ? OpacityRole.bubblePending.opacity(ContrastLevel(appearance)) : 1)
    }

    /// Shows `image` in a media bubble.
    package func setMediaImage(_ image: NSImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        media.contents = image
        CATransaction.commit()
    }

    /// The bubble's fill colours as applied, top of the bubble first (for sidecars and tests); empty when the
    /// variant has no fill.
    package private(set) var fillStops: [SRGBValue] = []

    /// Builds the sublayers once.
    private func setUp() {
        masksToBounds = false
        fill.mask = shape
        fill.startPoint = CGPoint(x: 0.5, y: 0)
        fill.endPoint = CGPoint(x: 0.5, y: 1)
        media.mask = mediaMask
        media.contentsGravity = .resizeAspectFill
        edge.fillColor = nil
        edge.lineWidth = 1
        addSublayer(fill)
        addSublayer(media)
        addSublayer(selectionOverlay)
        addSublayer(edge)
    }

    /// The path for `style` at the current bounds, from the cache when the key matches.
    private func cachedOutline(for style: BubbleStyle) -> CGPath {
        let key = OutlineKey(size: bounds.size, side: style.side, tail: style.tail, scale: style.scale, direction: style.direction)
        if let outline, outlineKey == key {
            return outline
        }
        outlineKey = key
        let elements = BubbleShape.outline(
            body: CGRect(origin: .zero, size: bounds.size), side: style.side, tail: style.tail, scale: style.scale, direction: style.direction)
        let unflip = contentsAreFlipped() ? .identity : CGAffineTransform(translationX: 0, y: bounds.height).scaledBy(x: 1, y: -1)
        return BubbleShape.path(of: elements, transform: unflip)
    }

    /// The fill of `style`'s variant.
    private func applyFill(_ style: BubbleStyle, appearance: DesignAppearance) {
        let colours: [SRGBValue]
        switch style.variant {
        case .own(_, let stops):
            colours = contentsAreFlipped() ? [stops.top, stops.bottom] : [stops.bottom, stops.top]
        case .received, .media, .card:
            let grey = FabricColor.resolved(.bubbleReceived, in: appearance)
            colours = [grey, grey]
        case .stroked, .bare:
            colours = []
        }
        fillStops = contentsAreFlipped() ? colours : colours.reversed()
        fill.colors = colours.map(\.color.cgColor)
        fill.isHidden = colours.isEmpty
        media.isHidden = style.variant != .media
    }

    /// The edge of `style`: the stroke of a stroked bubble, and under Increase Contrast the `bubbleReceivedEdge` of
    /// received bubbles and cards.
    private func applyEdge(_ style: BubbleStyle, appearance: DesignAppearance, options: DisplayOptions) {
        switch style.variant {
        case .stroked:
            let role: ColourRole = style.side == .sent ? .replyQuoteStrokeOwn : .replyQuoteStrokeOther
            edge.strokeColor = FabricColor.resolved(role, in: appearance).color.cgColor
            edge.isHidden = false
        case .received, .card, .media:
            edge.strokeColor = FabricColor.resolved(.separator, in: appearance).color.cgColor
            edge.isHidden = options.contrast == .standard && !appearance.isHighContrast
        case .own, .bare:
            edge.isHidden = true
        }
    }
}

/// The cache key of a bubble's path.
nonisolated private struct OutlineKey: Hashable {
    /// The body's size.
    let size: CGSize
    /// The side.
    let side: BubbleSide
    /// The tail.
    let tail: BubbleTail
    /// The scale.
    let scale: TranscriptScale
    /// The direction.
    let direction: LayoutDirection
}

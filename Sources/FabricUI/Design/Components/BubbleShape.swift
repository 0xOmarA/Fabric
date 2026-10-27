package import QuartzCore

/// The outline of a message bubble (DESIGN.md C5): a rounded body with continuous corners of `bubbleRadius` and, on the
/// last bubble of a run, the curled tail fitted in prototype check P9 and frozen here.
///
/// Paths are in flipped coordinates (y grows down), as the spec gives the tail's points. The tail is built for a sent
/// bubble at the body's bottom trailing corner (X, Y), every offset times the transcript scale `s`:
///
/// - the side edge runs straight down from the top corner to (X, Y − 13.5);
/// - a cubic to the waist (X − 7.5, Y − 2.25), controls (X − 1, Y − 7.5) and (X − 5.25, Y − 4);
/// - a cubic to the tip (X − 6.25, Y + 5), controls (X − 9.5, Y + 1.75) and (X − 6.5, Y + 3.5);
/// - a cubic back to the bottom edge at (X − 17, Y), controls (X − 9.25, Y + 6.25) and (X − 12.5, Y + 2);
/// - the bottom edge runs straight to the bottom leading corner; there is no bottom trailing corner.
///
/// A received bubble mirrors the path, and so does a right-to-left layout; the tail never passes the body's side edge,
/// so a bubble's edges do not move with its run position.
///
/// ```swift
/// let outline = BubbleShape.path(body: frame, side: .sent, tail: .curled, scale: .standard)
/// shapeLayer.path = outline
/// ```
nonisolated package enum BubbleShape {
    /// The bubble's outline around `body`, in flipped coordinates.
    package static func path(
        body: CGRect, side: BubbleSide, tail: BubbleTail, scale: TranscriptScale, direction: LayoutDirection = .leftToRight
    ) -> CGPath {
        path(of: outline(body: body, side: side, tail: tail, scale: scale, direction: direction))
    }

    /// A path of `elements`, each point mapped through `transform`.
    package static func path(of elements: [PathElement], transform: CGAffineTransform = .identity) -> CGPath {
        let path = CGMutablePath()
        for element in elements {
            switch element {
            case .move(let point): path.move(to: point.applying(transform))
            case .line(let point): path.addLine(to: point.applying(transform))
            case .curve(let control1, let control2, let end):
                path.addCurve(to: end.applying(transform), control1: control1.applying(transform), control2: control2.applying(transform))
            case .close: path.closeSubpath()
            }
        }
        return path
    }

    /// The bubble's outline as path elements, in flipped coordinates (what `path` draws, as values a test can read).
    package static func outline(
        body: CGRect, side: BubbleSide, tail: BubbleTail, scale: TranscriptScale, direction: LayoutDirection = .leftToRight
    ) -> [PathElement] {
        let radius = FabricMetric.bubbleRadius(height: body.height, scale: scale)
        var elements: [PathElement] = []
        switch tail {
        case .none:
            appendBody(to: &elements, body: body, radius: radius)
        case .curled:
            appendTailedBody(to: &elements, body: body, radius: radius, scale: scale.factor)
        }
        guard tailCorner(side: side, direction: direction) == .left else {
            return elements
        }
        return elements.map { $0.mirrored(aroundX: body.midX) }
    }

    /// The physical corner the tail curls at: received bubbles at the bottom leading corner, sent at the bottom trailing
    /// corner, mirrored in right-to-left layouts.
    package static func tailCorner(side: BubbleSide, direction: LayoutDirection) -> PhysicalEdge {
        switch (side, direction) {
        case (.sent, .leftToRight), (.received, .rightToLeft): .right
        case (.received, .leftToRight), (.sent, .rightToLeft): .left
        }
    }

    /// The frozen tail of a sent bubble whose body's bottom trailing corner is `corner`, at scale factor `s`: the
    /// point where the side edge meets the tail and the three cubic segments that follow it.
    package static func tail(corner: CGPoint, scale s: CGFloat) -> FrozenTail {
        func point(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint {
            CGPoint(x: corner.x + dx * s, y: corner.y + dy * s)
        }
        return FrozenTail(
            sideEnd: point(0, -13.5),
            segments: [
                TailSegment(control1: point(-1, -7.5), control2: point(-5.25, -4), end: point(-7.5, -2.25)),
                TailSegment(control1: point(-9.5, 1.75), control2: point(-6.5, 3.5), end: point(-6.25, 5)),
                TailSegment(control1: point(-9.25, 6.25), control2: point(-12.5, 2), end: point(-17, 0)),
            ])
    }

    /// A rounded body with four continuous corners.
    private static func appendBody(to outline: inout [PathElement], body: CGRect, radius: CGFloat) {
        let corners = CornerGeometry(body: body, radius: radius)
        outline.append(.move(CGPoint(x: body.minX + corners.reachX, y: body.minY)))
        corners.appendTopTrailing(to: &outline)
        outline.append(.line(CGPoint(x: body.maxX, y: body.maxY - corners.reachY)))
        corners.appendBottomTrailing(to: &outline)
        outline.append(.line(CGPoint(x: body.minX + corners.reachX, y: body.maxY)))
        corners.appendBottomLeading(to: &outline)
        outline.append(.line(CGPoint(x: body.minX, y: body.minY + corners.reachY)))
        corners.appendTopLeading(to: &outline)
        outline.append(.close)
    }

    /// A rounded body whose bottom trailing corner is replaced by the frozen tail.
    private static func appendTailedBody(to outline: inout [PathElement], body: CGRect, radius: CGFloat, scale: CGFloat) {
        let corners = CornerGeometry(body: body, radius: radius)
        let tail = tail(corner: CGPoint(x: body.maxX, y: body.maxY), scale: scale)
        outline.append(.move(CGPoint(x: body.minX + corners.reachX, y: body.minY)))
        corners.appendTopTrailing(to: &outline)
        outline.append(.line(tail.sideEnd))
        for segment in tail.segments {
            outline.append(.curve(segment.control1, segment.control2, segment.end))
        }
        outline.append(.line(CGPoint(x: body.minX + corners.reachX, y: body.maxY)))
        corners.appendBottomLeading(to: &outline)
        outline.append(.line(CGPoint(x: body.minX, y: body.minY + corners.reachY)))
        corners.appendTopLeading(to: &outline)
        outline.append(.close)
    }
}

/// The corners of a bubble body. Where both sides leave room (each at least `continuousExtent` times the radius
/// twice), a corner is the continuous curve of AppKit's `cornerCurve = .continuous` (the widely used cubic
/// approximation); otherwise, as on a capsule, it is a circular arc, which is what a continuous corner tends to there.
nonisolated private struct CornerGeometry {
    /// The body.
    let body: CGRect
    /// The corner radius.
    let radius: CGFloat
    /// Whether the corners are continuous curves.
    let continuous: Bool

    /// How far a continuous corner reaches along each edge, in radii.
    static let continuousExtent: CGFloat = 1.52866483

    /// The corners of `body` at `radius`.
    init(body: CGRect, radius: CGFloat) {
        self.body = body
        self.radius = radius
        let room = 2 * Self.continuousExtent * radius
        continuous = body.width >= room && body.height >= room
    }

    /// How far a corner reaches along the horizontal edges.
    var reachX: CGFloat {
        continuous ? Self.continuousExtent * radius : radius
    }

    /// How far a corner reaches along the vertical edges.
    var reachY: CGFloat {
        reachX
    }

    /// The top trailing corner, from the top edge to the trailing edge.
    func appendTopTrailing(to outline: inout [PathElement]) {
        appendCorner(to: &outline, corner: CGPoint(x: body.maxX, y: body.minY), towardX: -1, towardY: 1, horizontalFirst: true)
    }

    /// The bottom trailing corner, from the trailing edge to the bottom edge.
    func appendBottomTrailing(to outline: inout [PathElement]) {
        appendCorner(to: &outline, corner: CGPoint(x: body.maxX, y: body.maxY), towardX: -1, towardY: -1, horizontalFirst: false)
    }

    /// The bottom leading corner, from the bottom edge to the leading edge.
    func appendBottomLeading(to outline: inout [PathElement]) {
        appendCorner(to: &outline, corner: CGPoint(x: body.minX, y: body.maxY), towardX: 1, towardY: -1, horizontalFirst: true)
    }

    /// The top leading corner, from the leading edge to the top edge.
    func appendTopLeading(to outline: inout [PathElement]) {
        appendCorner(to: &outline, corner: CGPoint(x: body.minX, y: body.minY), towardX: 1, towardY: 1, horizontalFirst: false)
    }

    /// One corner at `corner`, whose body lies toward (`towardX`, `towardY`); `horizontalFirst` when the path arrives
    /// along the horizontal edge. The edge runs straight to where the corner starts, then the corner curves.
    private func appendCorner(to outline: inout [PathElement], corner: CGPoint, towardX: CGFloat, towardY: CGFloat, horizontalFirst: Bool) {
        // Offsets along the arriving edge (a) and across (b), in radii, of the continuous curve's points.
        let points: [CGPoint]
        if continuous {
            points = [
                CGPoint(x: 1.08849323, y: 0), CGPoint(x: 0.86840701, y: 0), CGPoint(x: 0.63149399, y: 0.07491100),
                CGPoint(x: 0.37282401, y: 0.16905001), CGPoint(x: 0.16905001, y: 0.37282401), CGPoint(x: 0.07491100, y: 0.63149399),
                CGPoint(x: 0, y: 0.86840701), CGPoint(x: 0, y: 1.08849323), CGPoint(x: 0, y: Self.continuousExtent),
            ]
        } else {
            let k: CGFloat = 0.55228475
            points = [CGPoint(x: 1 - k, y: 0), CGPoint(x: 0, y: 1 - k), CGPoint(x: 0, y: 1)]
        }
        let mapped = points.map { offset -> CGPoint in
            let along = offset.x * radius, across = offset.y * radius
            return horizontalFirst
                ? CGPoint(x: corner.x + towardX * along, y: corner.y + towardY * across)
                : CGPoint(x: corner.x + towardX * across, y: corner.y + towardY * along)
        }
        let reach = continuous ? Self.continuousExtent * radius : radius
        let start = horizontalFirst
            ? CGPoint(x: corner.x + towardX * reach, y: corner.y) : CGPoint(x: corner.x, y: corner.y + towardY * reach)
        outline.append(.line(start))
        var index = 0
        while index &+ 2 < mapped.count {
            outline.append(.curve(mapped[index], mapped[index &+ 1], mapped[index &+ 2]))
            index = index &+ 3
        }
    }
}

/// One element of a bubble's outline.
nonisolated package enum PathElement: Sendable, Hashable {
    /// Start a subpath at a point.
    case move(CGPoint)
    /// A straight line to a point.
    case line(CGPoint)
    /// A cubic curve: first control, second control, end.
    case curve(CGPoint, CGPoint, CGPoint)
    /// Close the subpath.
    case close

    /// The points of the element, controls first.
    package var points: [CGPoint] {
        switch self {
        case .move(let point), .line(let point): [point]
        case .curve(let control1, let control2, let end): [control1, control2, end]
        case .close: []
        }
    }

    /// The element reflected across the vertical line at `x`.
    package func mirrored(aroundX x: CGFloat) -> PathElement {
        func flip(_ point: CGPoint) -> CGPoint {
            CGPoint(x: 2 * x - point.x, y: point.y)
        }
        switch self {
        case .move(let point): return .move(flip(point))
        case .line(let point): return .line(flip(point))
        case .curve(let control1, let control2, let end): return .curve(flip(control1), flip(control2), flip(end))
        case .close: return .close
        }
    }
}

/// The frozen tail's points (DESIGN.md C5).
nonisolated package struct FrozenTail: Sendable, Hashable {
    /// Where the straight side edge ends and the tail begins.
    package let sideEnd: CGPoint
    /// The three cubic segments: to the waist, to the tip, back to the bottom edge.
    package let segments: [TailSegment]
}

/// One cubic segment of the tail.
nonisolated package struct TailSegment: Sendable, Hashable {
    /// The first control point.
    package let control1: CGPoint
    /// The second control point.
    package let control2: CGPoint
    /// The segment's end.
    package let end: CGPoint
}

/// Whose message a bubble holds.
nonisolated package enum BubbleSide: Sendable, Hashable, CaseIterable {
    /// One's own message, at the trailing side.
    case sent
    /// Another's message, at the leading side.
    case received
}

/// Whether a bubble carries the curled tail.
nonisolated package enum BubbleTail: Sendable, Hashable, CaseIterable {
    /// No tail: a bubble that is not the last of its run.
    case none
    /// The curled tail of the last (or only) bubble of a run.
    case curled
}

/// A bubble's place in a run of messages from one sender.
nonisolated package enum RunPosition: Sendable, Hashable, CaseIterable {
    /// Alone.
    case single
    /// The first of several.
    case first
    /// Between the first and the last.
    case middle
    /// The last of several.
    case last

    /// Only `single` and `last` have a tail; radius and insets do not change with position.
    package var tail: BubbleTail {
        switch self {
        case .single, .last: .curled
        case .first, .middle: .none
        }
    }
}

/// The direction the interface is laid out in.
nonisolated package enum LayoutDirection: Sendable, Hashable, CaseIterable {
    /// Left to right.
    case leftToRight
    /// Right to left (Arabic, Hebrew).
    case rightToLeft
}

/// A physical side of a rectangle.
nonisolated package enum PhysicalEdge: Sendable, Hashable {
    /// The left side.
    case left
    /// The right side.
    case right
}

/// A bubble's size from its text (DESIGN.md C5, 2.3): the text measured at most `textWidthLimit` wide, plus the insets;
/// never wider than `maxBubbleWidth` and never narrower than tall.
///
/// ```swift
/// let limit = BubbleGeometry.textWidthLimit(transcriptWidth: width, scale: scale)
/// let body = BubbleGeometry.bodySize(text: measured, transcriptWidth: width, scale: scale)
/// ```
nonisolated package enum BubbleGeometry {
    /// The widest the text inside a bubble is laid out: `maxBubbleWidth − 2 × bubbleInsetH`.
    package static func textWidthLimit(transcriptWidth: CGFloat, scale: TranscriptScale) -> CGFloat {
        max(0, FabricMetric.maxBubbleWidth(transcriptWidth: transcriptWidth) - 2 * FabricMetric[.bubbleInsetH, scale: scale])
    }

    /// The body's size for text of `text` size.
    package static func bodySize(text: CGSize, transcriptWidth: CGFloat, scale: TranscriptScale) -> CGSize {
        let height = text.height + 2 * FabricMetric[.bubbleInsetV, scale: scale]
        let width = min(text.width, textWidthLimit(transcriptWidth: transcriptWidth, scale: scale)) + 2 * FabricMetric[.bubbleInsetH, scale: scale]
        return CGSize(width: min(FabricMetric.maxBubbleWidth(transcriptWidth: transcriptWidth), max(width, height)), height: height)
    }
}

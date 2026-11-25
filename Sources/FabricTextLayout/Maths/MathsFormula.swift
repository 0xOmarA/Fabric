internal import CoreGraphics
internal import CoreText

/// The typesetter's entry point for the builder: a `data-mx-maths` source in, a typeset formula out, or the parse
/// error that makes the formula show the sender's fallback (owner decision 16, answer 9; CR-W12-46).
///
/// An inline formula (`span`) is set in text style, a block (`div`) in display style, both in the size and colour of
/// the text around them. A formula wider than its column is set again at a smaller size, down to half, so it fits
/// where it can; whether a formula is typeset depends on its source alone, never on the width, so the spoiler and
/// `details` counters agree with the writer whatever the column.
enum MathsFormula {
    /// The smallest scale a formula is shrunk to so it fits its column.
    static let minimumScale = 0.5

    /// The typeset formula of `source`, or the reason it cannot be typeset.
    static func typeset(
        _ source: String, mode: MathsMode, size: Double, color: TextColor, metrics: StyleMetrics, availableWidth: Double
    ) throws(MathsParseError) -> TypesetFormula {
        let list = try MathsParser.parse(source)
        let style: MathsStyle =
            switch mode {
            case .inline: .text
            case .display: .display
            }
        let box = MathsTypesetter(baseSize: size, color: color, metrics: metrics).box(of: list, in: style)
        LayoutMetering.record(.formulaTypesetting)
        guard box.width > availableWidth, box.width > 0 else {
            return TypesetFormula(box: box, color: color)
        }
        let scale = max(availableWidth / box.width, minimumScale)
        let shrunk = MathsTypesetter(baseSize: size * scale, color: color, metrics: metrics).box(of: list, in: style)
        LayoutMetering.record(.formulaTypesetting)
        return TypesetFormula(box: shrunk, color: color)
    }

    /// Whether `source` is typeset rather than shown as its fallback: the one decision the writer and the counters of
    /// unwritten content share.
    static func typesets(_ source: String) -> Bool {
        do {
            _ = try MathsParser.parse(source)
            return true
        } catch {
            return false
        }
    }
}

/// Whether a formula is inline or a block.
enum MathsMode: Hashable {
    /// `span data-mx-maths`: text style, on the line.
    case inline
    /// `div data-mx-maths`: display style, its own paragraph.
    case display
}

/// A typeset formula: the box the builder reserves in the text and the items `PlacedFormula` draws.
struct TypesetFormula {
    /// The formula's box.
    let box: MathsBox
    /// The colour of the text around it, which its glyphs carry and its rules and strokes are filled with.
    let color: TextColor

    /// The clearance beyond the formula's ink, above and below, that its object character also reserves, in points.
    /// On a line the formula sets, ink that reached the line box's edge would spill its antialiased edge, and the
    /// device pixel it falls on, out of every rectangle drawn from the line box: a closed spoiler would leave a sliver
    /// of the formula showing, and the selection and the source view's region would miss it. One point is a whole pixel
    /// at any backing scale.
    static let inkClearance = 1.0

    /// The space the formula's object character reserves: its box's width, and above and below the baseline the
    /// farther of its box's edge and its ink (`MathsBox.ink`: a radical's strokes or a stretched delimiter reach past
    /// TeX's height and depth) with `inkClearance` beyond, so the formula's ink lies inside its line box.
    var extent: FormulaExtent {
        let ink = box.ink
        return FormulaExtent(
            width: box.width, ascent: max(box.height, ink.top) + Self.inkClearance, descent: max(box.depth, ink.bottom) + Self.inkClearance)
    }
}

/// The space an inline object reserves around the baseline: a formula's width, height and depth.
struct FormulaExtent: Hashable {
    /// The advance width.
    let width: Double
    /// The extent above the baseline.
    let ascent: Double
    /// The extent below the baseline.
    let descent: Double
}

/// A formula moved to where Core Text placed its object character, ready to draw in the text's flipped coordinates.
///
/// Its glyph lines are made here, on the thread that prepares the text, and travel with the `PreparedText` to the main
/// actor, which only draws them.
struct PlacedFormula {
    /// What draws the formula, in its own coordinates.
    let drawables: [MathsDrawable]
    /// The formula's left edge and baseline in the text's flipped coordinate space.
    let origin: LayoutPoint
    /// The colour of its rules and strokes; its glyphs carry theirs in their attributes.
    let ink: MathsInk

    /// `formula` placed with its left edge and baseline at `origin`, its glyph lines made in `metrics`' appearance.
    init(_ formula: TypesetFormula, at origin: LayoutPoint, metrics: StyleMetrics) {
        drawables = formula.box.items.map { item in
            switch item {
            case .glyphs(let glyphs):
                .glyphs(glyphs, MathsGlyphRun.line(glyphs.text, attributes: LayoutResources.attributes(for: glyphs.attributes, metrics: metrics)))
            case .rule(let rule):
                .rule(rule)
            case .polygon(let points):
                .polygon(points)
            }
        }
        self.origin = origin
        ink = LayoutResources.ink(of: formula.color, metrics: metrics)
    }

    /// The same formula `distance` higher, for a text shown from a later line (`PreparedText.window`).
    func moved(up distance: Double) -> PlacedFormula {
        PlacedFormula(drawables: drawables, origin: LayoutPoint(x: origin.x, y: origin.y - distance), ink: ink)
    }

    /// A formula of these parts.
    private init(drawables: [MathsDrawable], origin: LayoutPoint, ink: MathsInk) {
        self.drawables = drawables
        self.origin = origin
        self.ink = ink
    }

    /// Draws the formula into `context`, whose user space is the text's flipped space (y grows downwards).
    func draw(in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        if case .explicit(let color) = ink {
            context.setFillColor(color)
        }
        for drawable in drawables {
            switch drawable {
            case .glyphs(let glyphs, let line):
                context.saveGState()
                context.translateBy(x: origin.x + glyphs.x, y: origin.y - glyphs.y)
                context.scaleBy(x: glyphs.scaleX, y: glyphs.scaleY)
                context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                context.textPosition = .zero
                CTLineDraw(line, context)
                context.restoreGState()
            case .rule(let rule):
                context.fill(CGRect(x: origin.x + rule.x, y: origin.y - rule.top, width: rule.width, height: rule.height))
            case .polygon(let points):
                guard let first = points.first else {
                    continue
                }
                context.beginPath()
                context.move(to: CGPoint(x: origin.x + first.x, y: origin.y - first.y))
                for point in points.dropFirst() {
                    context.addLine(to: CGPoint(x: origin.x + point.x, y: origin.y - point.y))
                }
                context.closePath()
                context.fillPath()
            }
        }
    }

    /// The rectangle each drawable inks, in the text's flipped space: for tests and the source view.
    var inkRects: [LayoutRect] {
        drawables.map { drawable in
            switch drawable {
            case .glyphs(let glyphs, let line):
                let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                guard !bounds.isNull, !bounds.isEmpty else {
                    return LayoutRect(x: origin.x + glyphs.x, y: origin.y - glyphs.y, width: 0, height: 0)
                }
                return LayoutRect(
                    x: origin.x + glyphs.x + Double(bounds.minX) * glyphs.scaleX,
                    y: origin.y - glyphs.y - Double(bounds.maxY) * glyphs.scaleY,
                    width: Double(bounds.width) * glyphs.scaleX, height: Double(bounds.height) * glyphs.scaleY)
            case .rule(let rule):
                return LayoutRect(x: origin.x + rule.x, y: origin.y - rule.top, width: rule.width, height: rule.height)
            case .polygon(let points):
                let xs = points.map(\.x)
                let ys = points.map(\.y)
                let minX = xs.min() ?? 0
                let maxY = ys.max() ?? 0
                return LayoutRect(
                    x: origin.x + minX, y: origin.y - maxY, width: (xs.max() ?? 0) - minX, height: maxY - (ys.min() ?? 0))
            }
        }
    }
}

/// One drawing instruction of a placed formula.
enum MathsDrawable {
    /// Glyphs and the Core Text line that draws them.
    case glyphs(MathsGlyphs, CTLine)
    /// A filled rectangle.
    case rule(MathsRule)
    /// A filled polygon.
    case polygon([MathsPoint])
}

/// The colour a formula's rules and strokes are filled with.
enum MathsInk {
    /// The drawing context's fill colour, like the text's `.context` colour, so a selected row draws them in the
    /// colour of its state without a new layout.
    case context
    /// A fixed colour: the link colour or a sender's `data-mx-color`.
    case explicit(CGColor)
}

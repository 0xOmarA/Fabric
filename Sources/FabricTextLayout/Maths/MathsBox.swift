internal import CoreGraphics
internal import CoreText
internal import Foundation

/// A typeset piece of a formula: its extent around a baseline and the glyphs, rules and shapes that draw it.
///
/// Coordinates are TeX's: x grows to the right from the box's left edge and y grows upwards from its baseline, so
/// a box is placed by adding an offset to its items. `MathsTypesetter` builds formulas out of these the way TeX
/// builds hlists and vlists out of boxes; `PlacedFormula` finally moves a whole formula to where Core Text put its
/// object character.
struct MathsBox {
    /// The advance width.
    var width: Double
    /// The extent above the baseline.
    var height: Double
    /// The extent below the baseline.
    var depth: Double
    /// What draws the box, relative to its left edge and baseline.
    var items: [MathsItem]

    /// An empty box `width` wide: a kern, or the space of a null delimiter.
    static func space(_ width: Double) -> MathsBox {
        MathsBox(width: width, height: 0, depth: 0, items: [])
    }

    /// How far the ink of the box's items reaches above and below its baseline. TeX's height and depth are where the
    /// box sits, not where it inks: a radical's strokes, a stretched delimiter or a scaled glyph can reach past them.
    var ink: MathsInkExtent {
        items.reduce(MathsInkExtent(top: 0, bottom: 0)) { extent, item in
            switch item {
            case .glyphs(let glyphs):
                MathsInkExtent(
                    top: max(extent.top, glyphs.y + glyphs.inkTop * glyphs.scaleY),
                    bottom: max(extent.bottom, glyphs.inkBottom * glyphs.scaleY - glyphs.y))
            case .rule(let rule):
                MathsInkExtent(top: max(extent.top, rule.top), bottom: max(extent.bottom, -rule.y))
            case .polygon(let points):
                MathsInkExtent(
                    top: max(extent.top, points.map(\.y).max() ?? 0), bottom: max(extent.bottom, -(points.map(\.y).min() ?? 0)))
            }
        }
    }

    /// The items of the box moved by `x` to the right and `y` up.
    func items(shiftedBy x: Double, _ y: Double) -> [MathsItem] {
        items.map { $0.shifted(by: x, y) }
    }

    /// Boxes set side by side on one baseline, as TeX's hlist: widths add, height and depth are the largest.
    static func row(_ boxes: [MathsBox]) -> MathsBox {
        var result = MathsBox(width: 0, height: 0, depth: 0, items: [])
        for box in boxes {
            result.items += box.items(shiftedBy: result.width, 0)
            result.width += box.width
            result.height = max(result.height, box.height)
            result.depth = max(result.depth, box.depth)
        }
        return result
    }

    /// The box with `other` laid over it at `x`, raised by `y`; the extent grows to cover both, the width stays.
    func overlaid(with other: MathsBox, at x: Double, raisedBy y: Double) -> MathsBox {
        MathsBox(
            width: width, height: max(height, other.height + y), depth: max(depth, other.depth - y),
            items: items + other.items(shiftedBy: x, y))
    }
}

/// How far a box's ink reaches from its baseline, each side zero or more.
struct MathsInkExtent: Hashable {
    /// Above the baseline.
    let top: Double
    /// Below the baseline, positive downwards.
    let bottom: Double
}

/// One drawing instruction of a formula.
enum MathsItem {
    /// Glyphs on a baseline.
    case glyphs(MathsGlyphs)
    /// A filled rectangle: a fraction bar, a radical's overbar, an overline.
    case rule(MathsRule)
    /// A filled polygon: the strokes of a radical sign.
    case polygon([MathsPoint])

    /// The item moved by `x` to the right and `y` up.
    func shifted(by x: Double, _ y: Double) -> MathsItem {
        switch self {
        case .glyphs(let glyphs):
            .glyphs(MathsGlyphs(
                text: glyphs.text, size: glyphs.size, attributes: glyphs.attributes, x: glyphs.x + x, y: glyphs.y + y, scaleX: glyphs.scaleX,
                scaleY: glyphs.scaleY, inkTop: glyphs.inkTop, inkBottom: glyphs.inkBottom))
        case .rule(let rule):
            .rule(MathsRule(x: rule.x + x, y: rule.y + y, width: rule.width, height: rule.height))
        case .polygon(let points):
            .polygon(points.map { MathsPoint(x: $0.x + x, y: $0.y + y) })
        }
    }
}

/// A run of maths glyphs at a baseline origin, scaled about that origin (a delimiter grows taller by `scaleY`).
///
/// It holds what its Core Text line is made from rather than the line: measuring needs only the cached extents
/// (`MathsGlyphRun`), and `PlacedFormula` makes the lines for drawing, so no Core Text layout object is shared between
/// layouts or threads (Core Text's layout objects belong to one thread at a time).
struct MathsGlyphs {
    /// The code points.
    let text: String
    /// The font size.
    let size: Double
    /// The run's attributes: font and colour.
    let attributes: TextAttributes
    /// The origin's x.
    let x: Double
    /// The baseline's y.
    let y: Double
    /// The horizontal scale about the origin.
    let scaleX: Double
    /// The vertical scale about the origin.
    let scaleY: Double
    /// How far the unscaled run's ink rises above its baseline (`MathsGlyphRun.inkTop`).
    let inkTop: Double
    /// How far the unscaled run's ink drops below its baseline, positive downwards (`MathsGlyphRun.inkBottom`).
    let inkBottom: Double
}

/// A rectangle in a box's coordinates: `y` is its bottom edge.
struct MathsRule: Hashable {
    /// Left edge.
    let x: Double
    /// Bottom edge.
    let y: Double
    /// Width.
    let width: Double
    /// Height.
    let height: Double

    /// The top edge.
    var top: Double { y + height }
}

/// A point in a box's coordinates.
struct MathsPoint: Hashable {
    /// To the right of the box's left edge.
    let x: Double
    /// Above the box's baseline.
    let y: Double
}

/// The measured extent of one run of maths text: its advance and ink.
struct MathsGlyphRun {
    /// The advance width.
    let width: Double
    /// How far the ink rises above the baseline (zero for text without ink).
    let inkTop: Double
    /// How far the ink drops below the baseline, positive downwards (zero for text without ink).
    let inkBottom: Double
    /// The ink's left edge.
    let inkLeft: Double
    /// The ink's width.
    let inkWidth: Double

    /// Measures the line of `text` with the Core Text `attributes`: its typographic advance and the bounds of its
    /// glyph paths.
    init(text: String, attributes: NSDictionary) {
        let line = Self.line(text, attributes: attributes)
        width = CoreTextBridge.metrics(of: line).width
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        if ink.isNull || ink.isInfinite || ink.isEmpty {
            inkTop = 0
            inkBottom = 0
            inkLeft = 0
            inkWidth = 0
        } else {
            inkTop = Double(ink.maxY)
            inkBottom = Double(-ink.minY)
            inkLeft = Double(ink.minX)
            inkWidth = Double(ink.width)
        }
    }

    /// The Core Text line of `text` with `attributes`.
    static func line(_ text: String, attributes: NSDictionary) -> CTLine {
        let string = NSMutableAttributedString(string: text)
        CFAttributedStringSetAttributes(
            string as CFMutableAttributedString, CFRange(location: 0, length: string.length), attributes as CFDictionary, true)
        return CTLineCreateWithAttributedString(string)
    }
}

import CoreGraphics
import CoreText
import Foundation

@testable import FabricTextLayout

/// Typesets formulas for the maths tests and reads their geometry back out of the boxes: glyph positions and ink,
/// rules and strokes, in the formula's own TeX coordinates (x right from the left edge, y up from the baseline).
enum MathsProbe {
    /// The body size the tests typeset at: the standard sheet's 13 points.
    static let size = 13.0

    /// The box of `source` in `mode` at the standard size, with room to spare so nothing is shrunk.
    static func box(_ source: String, mode: MathsMode = .display) throws -> MathsBox {
        try MathsFormula.typeset(
            source, mode: mode, size: size, color: .context, metrics: StyleMetrics(sheet: .standard), availableWidth: 100_000
        ).box
    }

    /// Every glyph item of `box` whose text is `text`, left to right.
    static func glyphs(_ text: String, in box: MathsBox) -> [MathsGlyphs] {
        box.items.compactMap { item -> MathsGlyphs? in
            guard case .glyphs(let glyphs) = item, glyphs.text == text else {
                return nil
            }
            return glyphs
        }.sorted { $0.x < $1.x }
    }

    /// The only glyph item showing `text`.
    static func glyph(_ text: String, in box: MathsBox) throws -> MathsGlyphs {
        let found = glyphs(text, in: box)
        guard found.count == 1, let only = found.first else {
            throw MathsProbeError.glyphCount(text, found.count)
        }
        return only
    }

    /// The rules of `box`, bottom to top.
    static func rules(in box: MathsBox) -> [MathsRule] {
        box.items.compactMap { item -> MathsRule? in
            guard case .rule(let rule) = item else {
                return nil
            }
            return rule
        }.sorted { $0.y < $1.y }
    }

    /// The polygons of `box`.
    static func polygons(in box: MathsBox) -> [[MathsPoint]] {
        box.items.compactMap { item -> [MathsPoint]? in
            guard case .polygon(let points) = item else {
                return nil
            }
            return points
        }
    }

    /// The advance of a glyph item, scaled.
    static func advance(of glyphs: MathsGlyphs) -> Double {
        CoreTextBridge.metrics(of: line(of: glyphs)).width * glyphs.scaleX
    }

    /// The ink of a glyph item in the box's coordinates.
    static func ink(of glyphs: MathsGlyphs) -> Ink {
        let bounds = CTLineGetBoundsWithOptions(line(of: glyphs), .useGlyphPathBounds)
        return Ink(
            left: glyphs.x + Double(bounds.minX) * glyphs.scaleX, right: glyphs.x + Double(bounds.maxX) * glyphs.scaleX,
            bottom: glyphs.y + Double(bounds.minY) * glyphs.scaleY, top: glyphs.y + Double(bounds.maxY) * glyphs.scaleY)
    }

    /// The Core Text line a glyph item draws, made from its text and attributes in the standard sheet.
    static func line(of glyphs: MathsGlyphs) -> CTLine {
        MathsGlyphRun.line(glyphs.text, attributes: LayoutResources.attributes(for: glyphs.attributes, metrics: StyleMetrics(sheet: .standard)))
    }

    /// The maths axis of the system font at `size`, measured independently of the typesetter: the middle of the ink of
    /// U+2212 MINUS SIGN.
    static func axis(size: Double = size) -> Double {
        let bounds = CTLineGetBoundsWithOptions(line("\u{2212}", size: size), .useGlyphPathBounds)
        return Double(bounds.midY)
    }

    /// The x-height of the system font at `size`.
    static func xHeight(size: Double = size) -> Double {
        Double(CTFontGetXHeight(systemFont(size: size)))
    }

    /// The system font at `size`.
    static func systemFont(size: Double) -> CTFont {
        CTFontCreateUIFontForLanguage(.system, CGFloat(size), nil) ?? CTFontCreateWithName(".AppleSystemUIFont" as CFString, CGFloat(size), nil)
    }

    /// A line of `text` in the system font at `size`.
    static func line(_ text: String, size: Double) -> CTLine {
        let string = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): systemFont(size: size)])
        return CTLineCreateWithAttributedString(string)
    }

    /// The maths italic letter of an ASCII lower-case letter, from Unicode's layout of the Mathematical Alphanumeric
    /// Symbols block (U+1D44E onwards, the italic `h` at U+210E PLANCK CONSTANT).
    static func italic(_ letter: Character) -> String {
        guard letter != "h", let ascii = letter.asciiValue, let scalar = Unicode.Scalar(0x1D44E + UInt32(ascii) - 0x61) else {
            return "\u{210E}"
        }
        return String(Character(scalar))
    }

    /// TeX's rule thickness at the standard size (0.4 pt at 10 pt, at least half a point).
    static let ruleThickness = max(size * 0.04, 0.5)

    /// One maths unit at `size`.
    static func mu(size: Double = size) -> Double {
        size / 18
    }
}

/// Where a glyph item's ink is.
struct Ink {
    /// The left edge.
    let left: Double
    /// The right edge.
    let right: Double
    /// The bottom edge.
    let bottom: Double
    /// The top edge.
    let top: Double

    /// The horizontal centre.
    var centerX: Double { (left + right) / 2 }
}

/// A probe that found the wrong number of glyph items.
enum MathsProbeError: Error {
    /// `count` items show `text`, where one was expected.
    case glyphCount(String, Int)
}

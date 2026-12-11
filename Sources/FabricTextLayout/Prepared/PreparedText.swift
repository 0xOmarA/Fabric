package import CoreText
package import FabricCore
package import FabricRichText
package import Foundation

/// Core Text lines for one item, ready to draw (ES 1.7.8); not `Sendable`.
///
/// `TextLayoutEngine.prepare` creates these off the main actor and returns them once with `sending`; the main
/// actor caches them by layout key and `MessageTextView` draws `lines` with `CTLineDraw`, the `decorations` behind
/// and over them, and answers hit-tests and selections through the methods of this type. Every range it hands
/// out indexes `attributedString`, which holds the source text without layout-only spacing, and is snapped
/// to grapheme clusters (C97).
package final class PreparedText {
    /// Typeset lines with their origins and string ranges, top to bottom.
    package let lines: [PreparedLine]
    /// Ink geometry, built once with the shaped lines and reused for painting and tooltip placement.
    package let lineInks: [[LineInkSegment]]
    /// The layout width and the measured height.
    package let size: LayoutSize
    /// Link, mention, spoiler and disclosure hit regions, in document order.
    package let interactiveRegions: [InteractiveRegion]
    /// Backgrounds, bars, rules, strikethroughs and image slots the view draws around the lines.
    package let decorations: [TextDecoration]
    /// The attributed source text, for copying as rich text.
    package let attributedString: NSAttributedString
    /// The grapheme boundaries of `attributedString`.
    let boundaries: GraphemeBoundaries
    /// Where the glyphs of `lines` sit, for selection geometry.
    let glyphs: GlyphMap
    /// The inline images and typeset formulas with their alt text or LaTeX source, which `text(in:)` puts in place of
    /// the object characters.
    let objects: [InlineObjectText]
    /// Every formula (`data-mx-maths`) of the text, typeset or shown as its fallback, with its LaTeX source, in document
    /// order: what the source view (the tooltip on hover) and accessibility read (W12.6, owner decision 16 answer 19).
    package let maths: [MathsRegion]
    /// The typeset formulas, placed where their object characters are; `drawMaths(in:)` draws them.
    let formulas: [PlacedFormula]

    /// A prepared text; only the layout engine creates these.
    init(
        lines: [PreparedLine], size: LayoutSize, interactiveRegions: [InteractiveRegion], decorations: [TextDecoration],
        attributedString: NSAttributedString, boundaries: GraphemeBoundaries, glyphs: GlyphMap, objects: [InlineObjectText],
        maths: PlacedMaths
    ) {
        self.lines = lines
        lineInks = lines.map(\.inkSegments)
        self.size = size
        self.interactiveRegions = interactiveRegions
        self.decorations = decorations
        self.attributedString = attributedString
        self.boundaries = boundaries
        self.glyphs = glyphs
        self.objects = objects
        self.maths = maths.regions
        self.formulas = maths.formulas
    }

    /// The measurement of this text: what `TextLayoutEngine.measure` returns for the same request.
    package var measurement: TextMeasurement {
        TextMeasurement(height: size.height, lineCount: lines.count, interactiveRegions: interactiveRegions)
    }

    /// The whole text as one range.
    package var fullRange: TextRange {
        boundaries.all
    }

    /// The smallest grapheme-aligned range containing the UTF-16 range `utf16Range` (from a mouse drag, the text
    /// input system or accessibility), clamped to the text.
    package func snapped(_ utf16Range: Range<Int>) -> TextRange {
        boundaries.snap(utf16Range)
    }

    /// Each code block's box and the code its copy button copies, without the paragraph's closing separator.
    package var codeBlocks: [(box: LayoutRect, code: String)] {
        decorations.compactMap { decoration in
            guard case .codeBlock = decoration.kind, let range = decoration.source, let box = decoration.rects.first else {
                return nil
            }
            let code = text(in: snapped(range))
            return (box, code.hasSuffix("\n") ? String(code.dropLast()) : code)
        }
    }

    /// The plain text of `range` for copying: inline images become their alt text and typeset formulas their LaTeX
    /// source; a formula shown as its fallback copies the fallback, as it reads.
    package func text(in range: TextRange) -> String {
        let string = attributedString.string
        let pieces = objects.filter { range.utf16Range.contains($0.offset) }.reduce(into: TextPieces(start: range.lowerBound.utf16Offset)) { pieces, object in
            pieces.append(Self.substring(of: string, from: pieces.start, to: object.offset))
            pieces.append(object.alt.revealForDisplay())
            pieces.start = object.offset + 1
        }
        // Layout uses a line separator for a break inside a paragraph. Export the plain-text newline.
        return (pieces.text + Self.substring(of: string, from: pieces.start, to: range.upperBound.utf16Offset))
            .replacing("\u{2028}", with: "\n")
    }

    /// The part of `string` between two UTF-16 offsets that lie on grapheme boundaries.
    private static func substring(of string: String, from start: Int, to end: Int) -> String {
        let utf16 = string.utf16
        guard start < end, let lower = utf16.index(utf16.startIndex, offsetBy: start, limitedBy: utf16.endIndex),
            let upper = utf16.index(utf16.startIndex, offsetBy: end, limitedBy: utf16.endIndex)
        else {
            return ""
        }
        return String(string[lower..<upper])
    }
}

/// One typeset line of a `PreparedText`; not `Sendable` because it holds the `CTLine`.
package struct PreparedLine {
    /// The Core Text line, drawn with `CTLineDraw` after moving the text position to `origin`.
    package let line: CTLine
    /// The baseline origin: the line's leading edge and its baseline, in the text's flipped coordinate space.
    package let origin: LayoutPoint
    /// The text the line shows, snapped to grapheme clusters.
    package let range: TextRange
    /// Ascent, descent, leading and width.
    package let metrics: LineMetrics
    /// The difference between the line box and the font's typographic height, split evenly above and below.
    /// An exact jumbo emoji line can take less space than its font's typographic metrics.
    package let padding: Double
    /// The source offsets when Core Text was given extra characters for chip padding.
    let offsets: LineTextOffsets?
    /// Ink comes from the shaped glyphs, independent of the line's position.
    let cachedInk: [LineInkSegment]?

    /// A line at `origin` whose box is its glyphs' height plus `padding`.
    package init(line: CTLine, origin: LayoutPoint, range: TextRange, metrics: LineMetrics, padding: Double = 0) {
        self.init(line: line, origin: origin, range: range, metrics: metrics, padding: padding, offsets: nil)
    }

    /// A line whose typesetting indices may differ from its source indices.
    init(
        line: CTLine, origin: LayoutPoint, range: TextRange, metrics: LineMetrics, padding: Double, offsets: LineTextOffsets?,
        cachedInk: [LineInkSegment]? = nil
    ) {
        self.line = line
        self.origin = origin
        self.range = range
        self.metrics = metrics
        self.padding = padding
        self.offsets = offsets
        self.cachedInk = cachedInk
    }

    /// The original index corresponding to a Core Text index.
    func sourceOffset(at index: Int) -> Int {
        guard let offsets, offsets.source.indices.contains(index) else { return index }
        return offsets.source[index]
    }

    /// The top of the line box, its padding included: hit-testing reads it, so the lines tile the text with no gaps.
    package var top: Double {
        glyphTop - padding / 2
    }

    /// The top of the glyphs' box: the baseline less the ascent.
    package var glyphTop: Double {
        origin.y - metrics.ascent
    }

    /// The bottom of the line box, its padding included.
    package var bottom: Double {
        top + metrics.height + padding
    }
}

/// Something the view draws around the lines.
package struct TextDecoration: Sendable, Hashable {
    /// What to draw.
    package let kind: DecorationKind
    /// Where, in the text's flipped coordinate space.
    package let rects: [LayoutRect]
    /// A code block's paragraph, the UTF-16 range its copy button copies; nil for every other decoration.
    var source: Range<Int>? = nil
}

/// What a decoration is; the view picks the system colour of each kind for the current appearance.
package enum DecorationKind: Sendable, Hashable {
    /// A pill background behind a mention.
    case pill(MentionTarget)
    /// A cover over a hidden spoiler; the view stops drawing it once the spoiler is revealed.
    case spoiler(SpoilerID)
    /// A background behind inline code.
    case inlineCode
    /// A `data-mx-bg-color` background.
    case highlight(RGBColor)
    /// A line through struck-through text; each rectangle is the line itself.
    case strikethrough
    /// The slot of an inline image (a picture or a custom emote), sitting on the baseline; the view draws the image
    /// once it is fetched and a placeholder while it loads or after it failed.
    case inlineImage(InlineImage)
    /// The background of a code or maths block.
    case codeBlock
    /// The bar of a quote.
    case quoteBar
    /// A horizontal rule; each rectangle is the line itself.
    case rule
    /// A list item's bullet; each rectangle is the shape's box.
    case listBullet(ListBulletShape)
}

/// An inline image's source, alt text and kind, everything the view needs to fetch it and name it in a tooltip
/// (`image_packs.md`: a client MAY show an emote's `title`, its shortcode, as a tooltip).
package struct InlineImage: Sendable, Hashable {
    /// The `mxc` URI the media repository fetches (an `img` with any other source never becomes an image).
    package let source: MxcUri
    /// The alt text: what copying puts in the image's place and what accessibility announces.
    package let alt: UserText
    /// A picture with its declared size, or a custom emote with its title.
    package let kind: InlineImageKind

    /// An image of `source` with `alt` text, of `kind`.
    package init(source: MxcUri, alt: UserText, kind: InlineImageKind) {
        self.source = source
        self.alt = alt
        self.kind = kind
    }

    /// What hovering the image shows: an emote's title (its shortcode), else the alt text; nil when both are empty,
    /// so no empty tooltip appears.
    package var tooltip: UserText? {
        if case .customEmote(.some(let title)) = kind {
            return title
        }
        return alt.revealForDisplay().isEmpty ? nil : alt
    }
}

/// The object character of an inline image or a typeset formula and the text that stands for it.
struct InlineObjectText {
    /// The UTF-16 offset of the U+FFFC character.
    let offset: Int
    /// The image's alt text or the formula's LaTeX source.
    let alt: UserText
}

/// The copied text built so far and where the next uncopied piece starts.
private struct TextPieces {
    /// The UTF-16 offset of the next piece.
    var start: Int
    /// The text so far.
    var text = ""

    /// Appends a piece.
    mutating func append(_ piece: String) {
        text += piece
    }
}

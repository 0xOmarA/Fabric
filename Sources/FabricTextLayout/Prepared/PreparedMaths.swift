package import CoreGraphics
package import FabricCore

/// The formulas of a prepared text (W12.6): drawing the typeset ones and reading every formula's LaTeX source.
///
/// Every formula keeps its source whether it was typeset or fell back to the sender's HTML version, so the source
/// view (DESIGN [C41]: the LaTeX source as a tooltip on hover, owner decision 16 answer 19) shows it in both cases.
/// VoiceOver reads what is drawn: a typeset formula as its source, a fallen-back one as its fallback.
extension PreparedText {
    /// Draws the typeset formulas into `context`, whose user space is the text's flipped space: after the lines, before
    /// the decorations drawn over the text, so a spoiler still covers a formula inside it. Glyphs take their colour from
    /// their attributes (the context's fill colour for ordinary text, like the lines), rules and strokes from the same
    /// source.
    package func drawMaths(in context: CGContext) {
        for formula in formulas {
            formula.draw(in: context)
        }
    }

    /// The formula under `point`, if any, for the source view's tooltip.
    package func mathsRegion(at point: LayoutPoint) -> MathsRegion? {
        maths.first { region in region.rects.contains { $0.contains(point) } }
    }

    /// The text of `range` as accessibility reads it: like `text(in:)`, except that a typeset formula the range touches
    /// reads as its LaTeX source; a formula shown as its fallback, or as its source in monospace, reads as drawn.
    package func accessibilityText(in range: TextRange) -> String {
        var text = ""
        var cursor = range.lowerBound
        for region in maths where region.presentation == .typeset && region.range.utf16Range.overlaps(range.utf16Range) {
            guard region.range.upperBound > cursor else {
                continue
            }
            if region.range.lowerBound > cursor {
                text += self.text(in: TextRange(cursor, region.range.lowerBound))
            }
            text += region.source.revealForDisplay()
            cursor = min(region.range.upperBound, range.upperBound)
        }
        guard cursor < range.upperBound else {
            return text
        }
        return text + self.text(in: TextRange(cursor, range.upperBound))
    }
}

/// A formula of a prepared text: its LaTeX source, the text it occupies and how it shows.
package struct MathsRegion: Sendable, Hashable {
    /// The `data-mx-maths` source, exactly as the event carried it.
    package let source: UserText
    /// The text the formula occupies: its object character when typeset, its fallback or source text otherwise.
    package let range: TextRange
    /// Where the formula is, one rectangle per line and direction run, in the text's flipped space.
    package let rects: [LayoutRect]
    /// Whether it was typeset.
    package let presentation: MathsPresentation
}

/// How a formula shows.
package enum MathsPresentation: Sendable, Hashable {
    /// Typeset by Fabric's maths typesetter.
    case typeset
    /// The sender's HTML version, because the typesetter cannot set the source.
    case fallback
    /// The source in monospace, because the typesetter cannot set it and the fallback shows nothing.
    case source
}

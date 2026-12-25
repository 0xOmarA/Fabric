internal import FabricCore
internal import FabricRichText

/// A document flattened into one string with everything the typesetter needs to know about it, before any Core
/// Text object exists.
///
/// `AttributedBuilder` produces it from a `LayoutRequest`; `AttributedAssembly` turns it into the attributed
/// string and `Typesetter` lays that string out. Every offset is a UTF-16 offset into `text`, the one string
/// instance the attributed string is created from, so the grapheme boundaries computed from `text` index exactly
/// what Core Text sees (ES 1.7.8).
struct BuiltContent {
    /// The whole text: paragraphs separated by `\n`, hard line breaks as U+2028, inline images as U+FFFC.
    let text: String
    /// The paragraphs in order; together they cover `text`.
    let paragraphs: [ParagraphSpec]
    /// Attribute runs in order, adjacent runs with equal attributes merged.
    let runs: [AttributeRun]
    /// Links, pills, spoilers, disclosure summaries and inline decorations, in document order.
    let spans: [Span]
    /// Space above the first paragraph: the margin of a quote or code block that opens the text.
    var leadingSpace: Double = 0
    /// Space below the last paragraph: the margin of a quote or code block that ends the text.
    var trailingSpace: Double = 0
    var hasWidthDependentFormula = false
}

extension BuiltContent {
    /// "…": what stands in front of an excerpt, for the text left out above it.
    static let leadingEllipsis = "\u{2026}"

    /// The content from UTF-16 offset `start` on, with "…" in front for the text left out above it: a search result
    /// folded around its match starts mid-message, and says so as Slack's results do (LEAD-1). Every range moves with
    /// the text; whatever ends before `start` is dropped and whatever begins before it starts at the cut. The "…" takes
    /// the attributes and the paragraph of the first character kept, and a list item cut after its marker lays out as
    /// plain text from the item's text edge. `start` is a line's start, so it never splits a cluster; an offset outside
    /// the text, or 0, leaves the content as it is.
    func excerpt(from start: Int) -> BuiltContent {
        let units = Array(text.utf16)
        guard start > 0, start < units.count else {
            return self
        }
        // A complete list marker already starts the excerpt. A character before
        // its leading tab would be set in the hanging indent, over the avatar.
        let startsItem = paragraphs.contains { $0.range.lowerBound == start && $0.format.role == .listItem }
        let prefix = startsItem ? "" : Self.leadingEllipsis
        let shift = prefix.utf16.count - start
        func moved(_ range: Range<Int>) -> Range<Int>? {
            let lower = max(range.lowerBound, start)
            guard range.upperBound > lower else {
                return nil
            }
            return (lower + shift)..<(range.upperBound + shift)
        }
        var paragraphs = paragraphs.compactMap { paragraph -> ParagraphSpec? in
            guard let range = moved(paragraph.range) else {
                return nil
            }
            guard paragraph.range.lowerBound < start else {
                return ParagraphSpec(range: range, format: paragraph.format, direction: paragraph.direction)
            }
            let format = paragraph.format
            let cut = ParagraphFormat(
                role: format.role == .listItem ? .text : format.role, leadingIndent: format.followingIndent,
                followingIndent: format.followingIndent, quoteBars: format.quoteBars, spacingBefore: format.spacingBefore,
                quotes: format.quotes)
            return ParagraphSpec(range: range, format: cut, direction: paragraph.direction)
        }
        var runs = runs.compactMap { run in moved(run.range).map { AttributeRun(range: $0, attributes: run.attributes) } }
        if !paragraphs.isEmpty {
            paragraphs[0].range = 0..<paragraphs[0].range.upperBound
        }
        if !runs.isEmpty {
            runs[0].range = 0..<runs[0].range.upperBound
        }
        let spans = spans.compactMap { span in moved(span.range).map { Span(range: $0, kind: span.kind) } }
        let kept = String(decoding: units[start...], as: UTF16.self)
        return BuiltContent(text: prefix + kept, paragraphs: paragraphs, runs: runs, spans: spans, trailingSpace: trailingSpace)
    }
}

/// One paragraph of the built text and how to lay it out.
struct ParagraphSpec {
    /// The paragraph's UTF-16 range, its trailing `\n` separator included.
    var range: Range<Int>
    /// Indents, spacing, quote bars and role.
    let format: ParagraphFormat
    /// The base direction its first strong character gives (left to right when it has none).
    let direction: TextDirection
}

/// How a paragraph is placed: what it is, where its lines start, the space before it and its quote bars.
struct ParagraphFormat: Hashable {
    let role: ParagraphRole
    /// Where the first line starts, measured from the leading edge.
    let leadingIndent: Double
    /// Where the following lines start; for a list item this is where the text after the marker starts.
    let followingIndent: Double
    /// The leading-edge positions of the bars of the quotes the paragraph is inside, outermost first.
    let quoteBars: [Double]
    /// The space above the paragraph when it is not the first.
    let spacingBefore: Double
    /// How a list item's marker is aligned to its tab stop before the text.
    var marker: ListMarkerTab = .none
    /// Which quote each of `quoteBars` belongs to.
    var quotes: [Int] = []
}

/// Where a list item's marker stands: a tab stop before the item's text that centres a bullet or ends a number.
struct ListMarkerTab: Hashable {
    /// The marker's alignment to its stop.
    let alignment: TextTabAlignment
    /// How far before the item's text the stop stands.
    let distance: Double

    /// No marker stop.
    static let none = ListMarkerTab(alignment: .natural, distance: 0)
}

/// How text aligns to a tab stop.
enum TextTabAlignment: Hashable {
    /// The text starts at the stop.
    case natural
    /// The text is centred on the stop.
    case center
    /// The text ends at the stop.
    case right
}

/// A tab stop of a paragraph.
struct TextTab: Hashable {
    /// The stop's position from the leading edge.
    let position: Double
    /// How text aligns to it.
    let alignment: TextTabAlignment
}

/// What a paragraph is, which decides its tab stops and decorations.
enum ParagraphRole: Hashable {
    /// Body text, a heading, a caption or a `details` summary.
    case text
    /// Up to three Unicode emoji or custom emotes on their larger line.
    case emojiOnly
    /// A list item's first paragraph: a marker, a tab to `followingIndent`, then the text.
    case listItem
    /// A code block, a maths block whose fallback shows nothing, or a typeset display formula: content on the code
    /// block background.
    case code
    /// A table row: cells separated by tabs, `columns` equal columns.
    case tableRow(columns: Int)
    /// A horizontal rule: no text, a fixed height and a line.
    case rule
}

/// A range of the built text and the attributes it carries.
struct AttributeRun {
    /// The UTF-16 range.
    var range: Range<Int>
    let attributes: TextAttributes
}

/// The character attributes of a run.
struct TextAttributes: Hashable {
    let font: FontKey
    /// Where the colour comes from.
    let color: TextColor
    /// Whether the text is underlined.
    let underline: UnderlineStyle
    /// Vertical shift for superscript and subscript.
    let baseline: BaselineShift
    /// Whether the run is text or a reserved inline object.
    let content: RunContent
    /// The advance an emoji among words takes, which its glyphs are kerned to; nil for every other run.
    var emojiAdvance: Double? = nil
}

/// Where a run's colour comes from.
enum TextColor: Hashable {
    /// The drawing context's fill colour, so the view can draw ordinary text in the label colour of its current
    /// state (selected rows, vibrancy) without a new layout.
    case context
    /// The appearance's link colour.
    case link
    /// The appearance's colour for a pill's text.
    case mention
    /// The ordinary text ink of the bold `@room` pill, independent of the message body role.
    case roomMention
    /// Inline code, with the sheet's ink for readers of the attributed string.
    case inlineCode(InkColour)
    /// A code block's text, with the sheet's ink for readers of the attributed string.
    case codeBlock(InkColour)
    /// A `data-mx-color` the sender declared.
    case declared(RGBColor)
    /// The quiet ink of a mark after the last word (`TrailingTextMark`), resolved by the drawer.
    case meta
}

/// Whether a run is underlined.
enum UnderlineStyle: Hashable {
    /// Not underlined.
    case none
    /// A single underline, which Core Text draws with the glyphs.
    case single
}

/// A run's vertical shift.
enum BaselineShift: Hashable {
    case none
    /// Shifted up (positive) or down (negative) by this many points.
    case offset(Double)
}

/// Whether a run shows glyphs or reserves space for an object.
enum RunContent: Hashable {
    case glyphs
    /// An inline image of this size on the baseline, through a run delegate.
    case object(LayoutSize)
    /// A typeset formula's box, through a run delegate with its depth below the baseline (W12.6).
    case formula(FormulaExtent)
}

/// A range of the built text with a meaning beyond its attributes.
struct Span {
    /// The UTF-16 range, not yet snapped to grapheme clusters.
    let range: Range<Int>
    /// What the range is.
    let kind: SpanKind
}

enum SpanKind {
    case link(LinkTarget)
    /// A pill, with the action a `matrix:` URI asked for (`RichInline.mention`), so a click carries the intent.
    case mention(MentionTarget, action: MatrixURIAction?)
    /// The sender's words over a link to a message (`MentionShape.wordsAndPill`), drawn as link text before the
    /// message's pill and opening the message as the pill does.
    case mentionWords(MentionTarget, action: MatrixURIAction?)
    case spoiler(SpoilerID)
    /// A `details` summary that opens or closes the block.
    case disclosure(DetailsID)
    /// Inline code, drawn on a background.
    case inlineCode
    /// A `data-mx-bg-color` background.
    case highlight(RGBColor)
    /// Struck-through text.
    case strikethrough
    /// An inline image of the reserved size, with its alt text, which copying puts in its place, and its kind, which
    /// names its tooltip.
    case inlineImage(InlineImage, size: LayoutSize)
    /// A formula (`data-mx-maths`): its LaTeX source and how it shows, typeset or as its fallback (W12.6).
    case maths(MathsSpan)
    /// A list item's bullet, an object character the view draws the shape over.
    case listBullet(ListBulletShape)
}

/// A formula's span: the LaTeX source every formula keeps and how the formula shows.
struct MathsSpan {
    /// The `data-mx-maths` source, for the source view, copying and accessibility.
    let source: UserText
    /// Typeset, or the sender's fallback, or the source in monospace.
    let presentation: MathsSpanPresentation
}

/// How a formula's span shows.
enum MathsSpanPresentation {
    /// Typeset: one object character the formula's box is drawn over.
    case typeset(TypesetFormula)
    /// The sender's HTML fallback, because the typesetter cannot set the source.
    case fallback
    /// The source in monospace, because the typesetter cannot set it and the fallback shows nothing.
    case source
}

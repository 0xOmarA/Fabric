internal import FabricRichText

/// Interactive regions and decorations from the spans and paragraph frames of a typeset text.
enum SpanGeometry {
    /// The formulas of `spans` (W12.6): each one's source, range, rectangles and presentation, and the typeset ones
    /// placed where Core Text put their object character, in document order (a formula before one inside its
    /// fallback, whose span the writer closes first).
    static func maths(of spans: [Span], glyphs: GlyphMap, boundaries: GraphemeBoundaries, metrics: StyleMetrics) -> PlacedMaths {
        var regions: [MathsRegion] = []
        var formulas: [PlacedFormula] = []
        for span in spans {
            guard case .maths(let maths) = span.kind else {
                continue
            }
            let range = boundaries.snap(span.range)
            let presentation: MathsPresentation
            switch maths.presentation {
            case .typeset(let formula):
                presentation = .typeset
                if let piece = glyphs.pieces(covering: range).first {
                    formulas.append(PlacedFormula(formula, at: LayoutPoint(x: piece.x, y: piece.line.origin.y), metrics: metrics))
                }
            case .fallback:
                presentation = .fallback
            case .source:
                presentation = .source
            }
            regions.append(MathsRegion(source: maths.source, range: range, rects: glyphs.rects(covering: range), presentation: presentation))
        }
        let ordered = regions.sorted { first, second in
            first.range.lowerBound != second.range.lowerBound
                ? first.range.lowerBound < second.range.lowerBound : first.range.upperBound > second.range.upperBound
        }
        return PlacedMaths(regions: ordered, formulas: formulas)
    }

    /// The interactive regions of `spans`: links, pills, spoilers and disclosure summaries, in document order.
    static func regions(of spans: [Span], glyphs: GlyphMap, boundaries: GraphemeBoundaries) -> [InteractiveRegion] {
        spans.compactMap { span in
            let target: RegionTarget? =
                switch span.kind {
                case .link(let link): .link(link)
                // `@room` names everyone in the conversation, not a place: it is drawn as a pill but is no link, so
                // it shows the arrow, takes no press and is no link to VoiceOver (DESIGN C41).
                case .mention(.roomNotification, _): nil
                case .mention(let mention, let action), .mentionWords(let mention, let action): .mention(mention, action: action)
                case .spoiler(let id): .spoiler(id)
                case .disclosure(let id): .disclosure(id)
                case .inlineCode, .highlight, .strikethrough, .inlineImage, .maths, .listBullet: nil
                }
            return target.map { target in
                let range = boundaries.snap(span.range)
                let rects = if case .mention = span.kind { pillBoxes(covering: range, glyphs: glyphs) } else { glyphs.rects(covering: range, includingPadding: true) }
                return InteractiveRegion(target: target, range: range, rects: rects)
            }
        }
    }

    /// The inline decorations of `spans`: pills, spoiler covers, code and highlight backgrounds, strikethrough
    /// lines and image slots.
    static func inlineDecorations(
        of spans: [Span], glyphs: GlyphMap, boundaries: GraphemeBoundaries, metrics: StyleMetrics, width: Double
    ) -> [TextDecoration] {
        spans.compactMap { span in
            let range = boundaries.snap(span.range)
            let boxes = { glyphs.rects(covering: range) }
            return switch span.kind {
            case .link, .disclosure, .maths, .mentionWords: nil
            case .mention(let target, _): TextDecoration(kind: .pill(target), rects: pillBoxes(covering: range, glyphs: glyphs))
            case .spoiler(let id): TextDecoration(kind: .spoiler(id), rects: glyphs.rects(covering: range, includingPadding: true))
            case .inlineCode: TextDecoration(kind: .inlineCode, rects: codeBoxes(covering: range, glyphs: glyphs, width: width))
            case .highlight(let color): TextDecoration(kind: .highlight(color), rects: boxes())
            case .strikethrough:
                TextDecoration(kind: .strikethrough, rects: glyphs.pieces(covering: range).map { piece in
                    let thickness = metrics.strikethroughThickness
                    return LayoutRect(
                        x: piece.x, y: piece.line.origin.y - metrics.strikethroughRise - thickness / 2, width: piece.width,
                        height: thickness)
                })
            case .inlineImage(let image, let size):
                TextDecoration(
                    kind: .inlineImage(image),
                    rects: glyphs.pieces(covering: range).map { piece in
                        LayoutRect(x: piece.x, y: piece.line.origin.y - size.height, width: piece.width, height: size.height)
                    })
            case .listBullet(let shape):
                TextDecoration(
                    kind: .listBullet(shape),
                    rects: glyphs.pieces(covering: range).map { piece in
                        let side = metrics.bulletSize(shape)
                        return LayoutRect(
                            x: piece.x + piece.width / 2 - side / 2, y: piece.line.origin.y - metrics.bulletRise - side / 2, width: side, height: side)
                    })
            }
        }
    }

    /// Each pill's fragment with its reserved edges, padded above and below the glyphs' line box.
    private static func pillBoxes(covering range: TextRange, glyphs: GlyphMap) -> [LayoutRect] {
        let padding = InlineCodeLayout.pillVerticalPadding
        return glyphs.pieces(covering: range, includingPadding: true).map { piece in
            LayoutRect(x: piece.x, y: piece.line.glyphTop - padding, width: piece.width, height: piece.line.metrics.height + 2 * padding)
        }
    }

    /// Each chip's fragment, including the reserved edges, clipped to the text column.
    private static func codeBoxes(covering range: TextRange, glyphs: GlyphMap, width: Double) -> [LayoutRect] {
        glyphs.pieces(covering: range, includingPadding: true).map(\.inlineCodeRect).compactMap { rect in
            /// The left edge within the column.
            let left = max(rect.x, 0)
            /// The right edge within the column.
            let right = min(rect.maxX, width)
            guard right > left else { return nil }
            return LayoutRect(x: left, y: rect.y, width: right - left, height: rect.height)
        }
    }

    /// The block decorations of the paragraph frames: code backgrounds, rules and quote bars, a bar running
    /// unbroken through consecutive paragraphs of the same quote.
    static func blockDecorations(of frames: [ParagraphFrame], width: Double, metrics: StyleMetrics) -> [TextDecoration] {
        let blocks = frames.compactMap { frame -> TextDecoration? in
            let indents = frame.paragraph.format.indents(within: width)
            let extent = HorizontalExtent.leading(indents.leading, width: width - indents.leading, direction: frame.direction, in: width)
            switch frame.paragraph.format.role {
            case .code:
                // Slack's box: from the paragraph's indent before its text's inset to the trailing edge, from the top of
                // the paragraph's padding to the bottom of it.
                let inset = metrics.codeInset
                let x = frame.direction == .rightToLeft ? extent.x : extent.x - inset
                return TextDecoration(
                    kind: .codeBlock,
                    rects: [LayoutRect(x: x, y: frame.top, width: extent.width + inset, height: frame.bottom - frame.top)],
                    source: frame.paragraph.range)
            case .rule:
                let y = frame.top + (frame.bottom - frame.top - metrics.ruleThickness) / 2
                return TextDecoration(kind: .rule, rects: [LayoutRect(x: extent.x, y: y, width: extent.width, height: metrics.ruleThickness)])
            case .text, .emojiOnly, .listItem, .tableRow:
                return nil
            }
        }
        return blocks + quoteBars(of: frames, width: width, metrics: metrics)
    }

    /// One decoration per quote bar, merged across consecutive paragraphs that share it.
    private static func quoteBars(of frames: [ParagraphFrame], width: Double, metrics: StyleMetrics) -> [TextDecoration] {
        let bars = frames.reduce(into: QuoteBarRuns(barWidth: metrics.quoteBarWidth)) { runs, frame in
            let positions = frame.paragraph.format.quoteBars.map { position in
                HorizontalExtent.leading(
                    min(position, width / 2), width: metrics.quoteBarWidth, direction: frame.direction, in: width
                ).x
            }
            let quotes = frame.paragraph.format.quotes
            runs.continue(with: positions.enumerated().map { ($1, quotes.indices.contains($0) ? quotes[$0] : 0) }, top: frame.top, bottom: frame.bottom)
        }
        return bars.finish().map { TextDecoration(kind: .quoteBar, rects: [$0]) }
    }
}

/// A horizontal extent measured from the leading edge, mirrored for right-to-left paragraphs.
private struct HorizontalExtent {
    /// The left edge in the text's coordinate space.
    let x: Double
    /// The width.
    let width: Double

    /// The extent that starts `offset` from the leading edge and is `width` wide, in a column of `columnWidth`.
    static func leading(_ offset: Double, width: Double, direction: TextDirection, in columnWidth: Double) -> HorizontalExtent {
        switch direction {
        case .leftToRight: HorizontalExtent(x: offset, width: width)
        case .rightToLeft: HorizontalExtent(x: columnWidth - offset - width, width: width)
        }
    }
}

/// Quote bars being extended paragraph by paragraph.
private struct QuoteBarRuns {
    /// The width of every bar.
    let barWidth: Double
    /// Bars still open, with the quote each belongs to.
    private var open: [(rect: LayoutRect, quote: Int)] = []
    /// Bars that ended.
    private var closed: [LayoutRect] = []

    /// Extends the open bars at `positions` down to `bottom`, starts new ones at `top`, and closes the bars the
    /// paragraph does not continue.
    mutating func `continue`(with bars: [(position: Double, quote: Int)], top: Double, bottom: Double) {
        func continues(_ bar: (rect: LayoutRect, quote: Int), _ next: (position: Double, quote: Int)) -> Bool {
            bar.rect.x == next.position && bar.quote == next.quote
        }
        closed += open.filter { bar in !bars.contains { continues(bar, $0) } }.map(\.rect)
        open = bars.map { next in
            let rect = open.first { continues($0, next) }.map { LayoutRect(x: $0.rect.x, y: $0.rect.y, width: $0.rect.width, height: bottom - $0.rect.y) }
                ?? LayoutRect(x: next.position, y: top, width: barWidth, height: bottom - top)
            return (rect, next.quote)
        }
    }

    /// Bars of `barWidth`, none open yet.
    init(barWidth: Double) {
        self.barWidth = barWidth
    }

    /// Every bar, closed ones first.
    func finish() -> [LayoutRect] {
        closed + open.map(\.rect)
    }
}

/// The formulas of a typeset text.
struct PlacedMaths {
    /// Every formula's region, typeset or not.
    let regions: [MathsRegion]
    /// The typeset formulas, placed.
    let formulas: [PlacedFormula]
}

internal import FabricCore
internal import FabricRichText

/// Turns a `RichDocument` into the built text a layout is made from (ES 1.7.8: `AttributedBuilder` builds the
/// attributed string inside the layout functions, so it never crosses isolation).
///
/// Blocks become paragraphs with indents, quote bars and spacing; inlines become attribute runs and spans. The
/// walk is total: every document, however deep or odd, yields some text (C97). It is the only part of the target
/// that reads user text (lint L5).
enum AttributedBuilder {
    /// The built text of `request`'s document.
    static func content(for request: LayoutRequest) -> BuiltContent {
        var writer = DocumentWriter(request: request)
        writer.write(request.document)
        return writer.finish()
    }
}

/// The state of one document walk: the output so far and the running spoiler and `details` counters.
struct DocumentWriter {
    /// Sizes and colours.
    let metrics: StyleMetrics
    /// Pill names.
    let names: any MentionNameLookup
    /// Which `details` blocks are open.
    let details: DetailsDisclosure
    /// The quiet mark after the last word, if the request asks for one.
    let trailingMark: TrailingTextMark?
    /// The text so far.
    var output = TextAccumulator()
    /// Spoilers met so far, which numbers the next one.
    var spoilerCount = 0
    /// `details` blocks met so far, which numbers the next one.
    var detailsCount = 0
    /// The column width.
    let width: Double
    /// The width the paragraph being written has for its text, which an inline formula wider than it shrinks to fit.
    var textWidth: Double

    /// A writer for `request`.
    init(request: LayoutRequest) {
        metrics = StyleMetrics(sheet: request.style)
        names = request.names
        details = request.details
        trailingMark = request.trailingMark
        width = Double(request.width.points)
        textWidth = width
    }

    /// Writes the whole document: an emoji-only message as one large paragraph in the emoji font, anything else
    /// block by block.
    mutating func write(_ document: RichDocument) {
        if case .emojiOnly(let count) = EmojiClassifier.classify(document), count <= RichMessageTypography.largeEmojiLimit,
            case .paragraph(let inlines)? = document.blocks.first {
            let font = FontKey(family: .emoji, weight: .regular, slant: .upright, size: metrics.largeEmojiSize)
            let attributes = TextAttributes.plain(font)
            let spacing = TextAttributes.plain(FontKey(family: .text, weight: .regular, slant: .upright, size: metrics.largeEmojiSize))
            for inline in inlines {
                guard case .text(let text) = inline else {
                    self.inlines([inline], attributes)
                    continue
                }
                largeEmojiText(text.revealForDisplay(), emoji: attributes, spacing: spacing)
            }
            if let trailingMark {
                appendMark(trailingMark, after: spacing)
            }
            output.closeParagraph(BlockContext.root(metrics).format(.emojiOnly), separatorAttributes: attributes)
        } else {
            blocks(document.blocks, in: .root(metrics), endingWith: trailingMark)
            let shown = document.blocks.filter { $0 != .paragraph([]) }
            if let first = shown.first, BlockFlow(first) == .boxed {
                output.leadingSpace = metrics.blockMargin
            }
            if trailingMark == nil, let last = shown.last, BlockFlow(last) == .boxed {
                output.trailingSpace = metrics.blockMargin
            }
        }
    }

    /// Appends a space in `space`'s face, then `mark` in its own size and the meta ink.
    private mutating func appendMark(_ mark: TrailingTextMark, after space: TextAttributes) {
        output.append(" ", space)
        output.append(mark.text, markAttributes(mark))
    }

    /// The mark's regular upright face at its own size, in the meta ink.
    private func markAttributes(_ mark: TrailingTextMark) -> TextAttributes {
        TextAttributes.plain(FontKey(family: .text, weight: .regular, slant: .upright, size: mark.pointSize)).colored(.meta)
    }

    /// Writes the text of a large-emoji line: emoji in the emoji face, the whitespace between them in the text face
    /// at the same size, because Apple Color Emoji's space is a full em wide and spread three emoji over half a line.
    private mutating func largeEmojiText(_ text: String, emoji: TextAttributes, spacing: TextAttributes) {
        var run = ""
        var runIsSpace = false
        for character in text {
            if character.isWhitespace != runIsSpace, !run.isEmpty {
                output.append(run, runIsSpace ? spacing : emoji)
                run = ""
            }
            runIsSpace = character.isWhitespace
            run.append(character)
        }
        if !run.isEmpty {
            output.append(run, runIsSpace ? spacing : emoji)
        }
    }

    /// The finished content.
    func finish() -> BuiltContent {
        output.finish()
    }

    /// The body text attributes.
    var bodyAttributes: TextAttributes {
        .plain(FontKey(family: .text, weight: .regular, slant: bodySlant, size: metrics.sheet.body?.pointSize ?? metrics.base))
    }

    /// The inherited slant of ordinary text, including headings inside an action.
    private var bodySlant: FontSlant { metrics.sheet.body?.italic == true ? .italic : .upright }

    /// Writes blocks spaced as Slack spaces them (`gap(after:empties:before:)`). The edited mark uses the same positions
    /// as the original message.
    mutating func blocks(_ blocks: [RichBlock], in context: BlockContext, endingWith mark: TrailingTextMark? = nil) {
        var previous: BlockFlow?
        var empties = 0
        func spacing(before flow: BlockFlow) -> Double {
            previous.map { gap(after: $0, empties: empties, before: flow) } ?? context.spacing
        }
        for (index, block) in blocks.enumerated() {
            if case .paragraph([]) = block {
                empties += 1
                continue
            }
            let flow = BlockFlow(block)
            let placement = context.spaced(spacing(before: flow))
            if let mark, index == blocks.count - 1, case .paragraph(let content) = block {
                textWidth = placement.textWidth(within: width)
                inlines(content, bodyAttributes)
                appendMark(mark, after: bodyAttributes)
                close(placement.format(.text))
                return
            }
            self.block(block, in: placement)
            previous = flow
            empties = 0
        }
        if let mark {
            let placement = context.spaced(spacing(before: .text))
            textWidth = placement.textWidth(within: width)
            output.append(mark.text, markAttributes(mark))
            close(placement.format(.text))
        }
    }

    /// The space between two blocks, as Slack's: a paragraph break between paragraphs and a line for each empty paragraph
    /// between them; a quote's or a code block's margin, collapsing with the next one; nothing between a list and text.
    /// Empty paragraphs beside a list, a quote or a code block are paragraph breaks of their own, inside the margins. A
    /// heading keeps Slack's small space under it, and meets what is above it as a paragraph does.
    private func gap(after previous: BlockFlow, empties: Int, before following: BlockFlow) -> Double {
        if previous == .heading {
            return max(metrics.headingBelow, following == .boxed ? metrics.blockMargin : 0) + Double(empties) * metrics.lineHeight
        }
        let next: BlockFlow = following == .heading ? .text : following
        if previous == .text, next == .text {
            return metrics.blockSpacing + Double(empties) * metrics.lineHeight
        }
        let margins = [previous, next].map { $0 == .boxed ? metrics.blockMargin : 0 }
        guard empties > 0 else {
            return margins.max() ?? 0
        }
        return margins.reduce(0, +) + Double(empties) * metrics.blockSpacing
    }

    /// Writes one block.
    mutating func block(_ block: RichBlock, in context: BlockContext) {
        textWidth = context.textWidth(within: width)
        switch block {
        case .paragraph(let content):
            inlines(content, bodyAttributes)
            close(context.format(.text))
        case .heading(let level, let content):
            let font = FontKey(family: .text, weight: metrics.headingWeight(level), slant: bodySlant, size: metrics.headingSize(level))
            inlines(content, .plain(font))
            close(context.format(.text))
        case .quote(let inner):
            blocks(inner, in: context.quoted(metrics, identity: output.paragraphCount))
        case .codeBlock(_, let code):
            codeParagraph(code.revealForDisplay(), in: context)
        case .maths(let source, let fallback):
            mathsBlock(source: source, fallback: fallback, in: context)
        case .list(let style, let items):
            list(style, items: items, in: context)
        case .table(let table):
            self.table(table, in: context)
        case .details(let summary, let body):
            self.details(summary: summary, body: body, in: context)
        case .rule:
            output.closeParagraph(context.format(.rule), separatorAttributes: bodyAttributes)
        }
    }

    /// Closes the open paragraph with `format`, separated by a body-font separator.
    mutating func close(_ format: ParagraphFormat) {
        output.closeParagraph(format, separatorAttributes: bodyAttributes)
    }

    /// Writes a block formula (`div data-mx-maths`, W12.6): typeset in display style as its own paragraph on the code
    /// block background, or, when the typesetter cannot set its source, the sender's fallback blocks, or the source as a
    /// code paragraph when the fallback shows nothing (`MathsDisplay`). Either way a span keeps the source.
    private mutating func mathsBlock(source: UserText, fallback: [RichBlock], in context: BlockContext) {
        output.hasWidthDependentFormula = true
        let formula: TypesetFormula
        do {
            formula = try MathsFormula.typeset(
                source.revealForDisplay(), mode: .display, size: metrics.base, color: .context, metrics: metrics,
                availableWidth: textWidth)
        } catch {
            let start = output.markStart()
            let presentation: MathsSpanPresentation
            switch MathsDisplay.of(source: source, fallback: fallback) {
            case .fallback(let shown):
                presentation = .fallback
                blocks(shown, in: context)
            case .source(let shown):
                presentation = .source
                codeParagraph(shown.revealForDisplay(), in: context)
            }
            output.addSpan(.maths(MathsSpan(source: source, presentation: presentation)), from: start)
            return
        }
        let start = output.markStart()
        output.append(Self.objectReplacement, bodyAttributes.reservingFormula(formula.extent))
        output.addSpan(.maths(MathsSpan(source: source, presentation: .typeset(formula))), from: start)
        close(context.format(.code))
    }

    /// Writes a code block, or a maths block whose fallback shows nothing, as one monospace paragraph whose line breaks are hard line breaks, so the
    /// block keeps one background and the typesetter treats it as one unit.
    ///
    /// The code sits in Slack's box (`rich-content/009`, `messages/046`): Roboto Mono at Slack's 12 pt for a 15 pt body, its
    /// text `codeInset` inside the box's edge, which starts at the paragraph's own indent.
    private mutating func codeParagraph(_ code: String, in context: BlockContext) {
        let normalized = code.replacing("\r\n", with: "\n").replacing("\r", with: "\n")
        let font = FontKey(family: .monospace, weight: .regular, slant: .upright, size: metrics.codeSize)
        let text = metrics.sheet.inks.codeBlock.map { TextAttributes.plain(font).colored(.codeBlock($0)) } ?? .plain(font)
        output.append(normalized.replacing("\n", with: "\u{2028}"), text)
        // The separator after the block is in the code's face too, so the body's taller face never stretches its last line.
        output.closeParagraph(context.indented(metrics.codeInset).format(.code), separatorAttributes: .plain(font))
    }

    /// Writes a list: each item's first paragraph starts with its marker between two tabs, a bullet centred and a number
    /// ended on a stop before the text, as Slack's markers stand, and everything else of the item is indented to the text.
    /// Items follow each other at the body's line pitch and a nested list follows its item directly, as Slack's compact
    /// lists do (A119); other blocks inside an item keep the block spacing.
    private mutating func list(_ style: ListStyle, items: [[RichBlock]], in context: BlockContext) {
        let nested = context.listed(metrics)
        for (offset, item) in items.enumerated() {
            textWidth = nested.textWidth(within: width)
            let itemContext = offset == 0 ? context : context.spaced(0)
            let format: ParagraphFormat
            switch style {
            case .bulleted:
                let shape = metrics.bullet(depth: nested.listDepth)
                output.append("\t", bodyAttributes)
                let start = output.markStart()
                output.append(Self.objectReplacement, bodyAttributes.reserving(LayoutSize(width: metrics.bulletSize(shape), height: 0)))
                output.addSpan(.listBullet(shape), from: start)
                output.append("\t", bodyAttributes)
                format = itemContext.listItemFormat(
                    contentIndent: nested.indent, marker: ListMarkerTab(alignment: .center, distance: metrics.bulletCentre))
            case .numbered(let start):
                output.append("\t" + metrics.number(start.number(at: offset), depth: nested.listDepth) + "\t", bodyAttributes)
                // The line starts a step before the item, so a wide number can end on its stop as Slack's hang into the gutter.
                format = itemContext.listItemFormat(
                    contentIndent: nested.indent, marker: ListMarkerTab(alignment: .right, distance: metrics.numberEnd),
                    leadingIndent: context.indent - metrics.listStep)
            }
            switch item.first {
            case .paragraph(let content):
                inlines(content, bodyAttributes)
                close(format)
                let rest = Array(item.dropFirst())
                if case .list? = rest.first {
                    blocks(rest, in: nested.spaced(0))
                } else {
                    blocks(rest, in: nested.spaced(metrics.blockSpacing))
                }
            case .some, .none:
                close(format)
                blocks(item, in: nested.spaced(metrics.blockSpacing))
            }
        }
    }

    /// Writes a table: an italic caption, then one paragraph per row with its cells separated by tabs and the
    /// header cells in bold. Cell blocks are flattened into one line of inline content.
    private mutating func table(_ table: RichTable, in context: BlockContext) {
        if case .present(let caption) = table.caption {
            let font = FontKey(family: .text, weight: .regular, slant: .italic, size: metrics.base)
            inlines(caption, .plain(font))
            close(context.format(.text))
        }
        let rows = table.header + table.body
        let columns = max(rows.map(\.cells.count).max() ?? 1, 1)
        textWidth = max(context.textWidth(within: width) / Double(columns), 1)
        for (offset, row) in rows.enumerated() {
            let rowContext = offset == 0 ? context : context.spaced(metrics.itemSpacing)
            for (position, cell) in row.cells.enumerated() {
                if position > 0 {
                    output.append("\t", bodyAttributes)
                }
                let weight: FontWeight =
                    switch cell.role {
                    case .header: .bold
                    case .data: .regular
                    }
                inlines(Self.flattened(cell.content), .plain(FontKey(family: .text, weight: weight, slant: .upright, size: metrics.base)))
            }
            close(rowContext.format(.tableRow(columns: columns)))
        }
    }

    /// Writes a `details` block: a disclosure marker and the summary as one region, then the body indented when
    /// the block is open. A closed body is still counted, so the identifiers of later spoilers and blocks do not
    /// change when this one opens.
    private mutating func details(summary: [RichInline], body: [RichBlock], in context: BlockContext) {
        let id = DetailsID(ordinal: detailsCount)
        detailsCount += 1
        let state = details.state(of: id)
        let start = output.markStart()
        output.append(metrics.disclosureMarker(state), bodyAttributes)
        inlines(summary, bodyAttributes)
        output.addSpan(.disclosure(id), from: start)
        close(context.format(.text))
        switch state {
        case .expanded:
            blocks(body, in: context.indented(metrics.quoteStep).spaced(metrics.itemSpacing))
        case .collapsed:
            let skipped = SkippedCounts.of(body)
            spoilerCount += skipped.spoilers
            detailsCount += skipped.details
        }
    }

    /// Block content as one line of inlines, blocks separated by spaces: what a table cell shows. A block formula
    /// becomes an inline one, typeset in text style or showing its fallback flattened, or its source as inline code when
    /// the fallback shows nothing.
    private static func flattened(_ blocks: [RichBlock]) -> [RichInline] {
        let parts = blocks.map { block -> [RichInline] in
            switch block {
            case .paragraph(let content), .heading(_, let content): content
            case .quote(let inner): flattened(inner)
            case .codeBlock(_, let code): [.styled(.code, [.text(code)])]
            case .maths(let source, let fallback):
                switch MathsDisplay.of(source: source, fallback: fallback) {
                case .fallback(let shown): [.maths(source: source, fallback: flattened(shown))]
                case .source(let shown): [.maths(source: source, fallback: [.styled(.code, [.text(shown)])])]
                }
            case .list(_, let items): flattened(items.flatMap { $0 })
            case .table(let table): flattened((table.header + table.body).flatMap(\.cells).flatMap(\.content))
            case .details(let summary, let body): summary + [.text(" ")] + flattened(body)
            case .rule: []
            }
        }
        return parts.filter { !$0.isEmpty }.enumerated().flatMap { offset, part in
            offset == 0 ? part : [.text(" ")] + part
        }
    }
}

/// How a block meets its neighbours in Slack's spacing.
enum BlockFlow: Equatable {
    /// A paragraph, table or `details` block.
    case text
    /// A heading.
    case heading
    /// A list.
    case list
    /// A quote, code block, formula or rule, which keeps a margin.
    case boxed

    /// The flow of `block`.
    init(_ block: RichBlock) {
        switch block {
        case .heading: self = .heading
        case .paragraph, .table, .details: self = .text
        case .list: self = .list
        case .quote, .codeBlock, .maths, .rule: self = .boxed
        }
    }
}

/// Plain attributes for a font: context colour, no underline, on the baseline, glyphs.
extension TextAttributes {
    /// Plain text in `font`.
    static func plain(_ font: FontKey) -> TextAttributes {
        TextAttributes(font: font, color: .context, underline: .none, baseline: .none, content: .glyphs)
    }
}

/// The spoilers and `details` blocks inside content that is not written (a closed `details` body).
private struct SkippedCounts {
    /// Spoilers.
    var spoilers = 0
    /// `details` blocks.
    var details = 0

    /// The counts inside `blocks`, in the order the writer would have met them.
    static func of(_ blocks: [RichBlock]) -> SkippedCounts {
        var counts = SkippedCounts()
        counts.add(blocks)
        return counts
    }

    /// Adds the counts of blocks. Table cells are flattened by the writer, so a `details` inside one is not a
    /// block there and is not counted here either. A maths block counts its fallback exactly when the writer writes
    /// it: when the typesetter cannot set its source (`MathsFormula.typesets`) and the fallback shows (`MathsDisplay`).
    private mutating func add(_ blocks: [RichBlock]) {
        for block in blocks {
            switch block {
            case .paragraph(let content), .heading(_, let content): add(content)
            case .quote(let inner): add(inner)
            case .list(_, let items): items.forEach { add($0) }
            case .table(let table):
                if case .present(let caption) = table.caption {
                    add(caption)
                }
                (table.header + table.body).flatMap(\.cells).forEach { addFlattened($0.content) }
            case .details(let summary, let body):
                details += 1
                add(summary)
                add(body)
            case .maths(let source, let fallback):
                if !MathsFormula.typesets(source.revealForDisplay()),
                    case .fallback(let shown) = MathsDisplay.of(source: source, fallback: fallback)
                {
                    add(shown)
                }
            case .codeBlock, .rule: break
            }
        }
    }

    /// Adds the counts of blocks the writer flattens into inlines, where `details` is just text.
    private mutating func addFlattened(_ blocks: [RichBlock]) {
        for block in blocks {
            switch block {
            case .paragraph(let content), .heading(_, let content): add(content)
            case .quote(let inner): addFlattened(inner)
            case .list(_, let items): items.forEach { addFlattened($0) }
            case .table(let table): (table.header + table.body).flatMap(\.cells).forEach { addFlattened($0.content) }
            case .details(let summary, let body):
                add(summary)
                addFlattened(body)
            case .maths(let source, let fallback):
                if !MathsFormula.typesets(source.revealForDisplay()),
                    case .fallback(let shown) = MathsDisplay.of(source: source, fallback: fallback)
                {
                    addFlattened(shown)
                }
            case .codeBlock, .rule: break
            }
        }
    }

    /// Adds the spoilers of inlines; a maths span counts its fallback exactly when the writer writes it: when the
    /// typesetter cannot set its source and the fallback shows (`MathsDisplay`).
    private mutating func add(_ inlines: [RichInline]) {
        for inline in inlines {
            switch inline {
            case .spoiler(_, let children):
                spoilers += 1
                add(children)
            case .styled(_, let children), .link(_, let children), .colored(_, let children): add(children)
            case .maths(let source, let fallback):
                if !MathsFormula.typesets(source.revealForDisplay()),
                    case .fallback(let shown) = MathsDisplay.of(source: source, fallback: fallback)
                {
                    add(shown)
                }
            case .mention, .text, .inlineImage, .lineBreak: break
            }
        }
    }
}

internal import CoreText
package import Foundation

/// The message chip's dimensions in points, shared by the typesetter and the view.
package enum InlineCodeLayout {
    /// The inside space at either horizontal edge, following Slack's inline code padding.
    package static let horizontalPadding = 3.0
    /// The inside space above the text, following Slack's inline code padding.
    package static let topPadding = 2.0
    /// The inside space below the text, following Slack's inline code padding.
    package static let bottomPadding = 1.0
    /// The edge thickness, following Slack's inline code padding.
    package static let border = 1.0
    /// The corner radius, following Slack's inline code padding.
    package static let radius = 3.0
    /// The space between a chip and the edge of its line, following Slack's inline code padding.
    package static let lineClearance = 1.0

    /// The stroke of a hollow list bullet at the standard size.
    package static let bulletStroke = 1.25

    /// The width a chip adds on each side of its text: the space between the chip's code and the text beside it is this
    /// and nothing more, in the transcript and in the message box alike.
    package static var advance: Double { horizontalPadding + border }

    /// The space a mention pill keeps on each side of its words, as Slack's pill pads them.
    package static let pillAdvance = 2.0
    /// The space a mention pill adds above and below the glyphs' box, as Slack's pill pads them.
    package static let pillVerticalPadding = 1.0
}

/// The code block's measures beside body text and where code's glyphs stand, the one definition the transcript's
/// typesetter and the message box both read, so code typed in the box is drawn as the sent message shows it. Inline
/// code's size is the design role's (`StyleSheet.inlineCodePointSize(besideBody:)` in the window's module).
package enum CodeType {
    /// A code block's text size beside a `body` point body: Slack's 12 pt beside its 15 pt body, in proportion at every
    /// text size.
    package static func blockPointSize(besideBody body: Double) -> Double {
        body * 12 / 15
    }

    /// A code block's line beside a `body` point body: Slack's 1.5 times its 12 pt code (`rich-content/008`), 18 pt beside
    /// a 15 pt body.
    package static func blockLineHeight(besideBody body: Double) -> Double {
        (blockPointSize(besideBody: body) * 1.5 * 2).rounded() / 2
    }

    /// Where Core Text puts the start of the glyph of each UTF-16 offset of `text` typeset as one line, from the line's
    /// start. TextKit 2's segments and caret put a kerned boundary in the middle of its kern, so a chip drawn behind
    /// code typed in the message box reads the code's real place here.
    package static func glyphStarts(of text: NSAttributedString) -> [Int: Double] {
        /// The line Core Text sets.
        let line = CTLineCreateWithAttributedString(text as CFAttributedString)
        /// The line's glyph runs.
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        return runs.reduce(into: [:]) { starts, run in
            for glyph in CoreTextBridge.glyphExtents(of: run) where starts[glyph.stringIndex] == nil {
                starts[glyph.stringIndex] = glyph.x
            }
        }
    }
}

/// Maps Core Text indices back to the unpadded string. Both edges of a spacer map to the same caret position.
struct LineTextOffsets {
    /// The original offset of each typesetting boundary, indexed by the typesetting offset.
    let source: ArraySlice<Int>
    /// Each spacer's typesetting offset and the adjacent code character it belongs to.
    let spacers: [Int: Int]

    /// Whether the line has a reserved chip edge.
    func hasSpacer(in line: CTLine) -> Bool {
        /// The Core Text indices used by the line.
        let range = CTLineGetStringRange(line)
        return (range.location..<(range.location + range.length)).contains { spacers[$0] != nil }
    }
}

/// A typesetting copy with blank runs around code. The original string keeps all selection and copying indices.
struct InlineCodeTypesetting {
    /// The typesetter containing the spacers at the original span edges.
    let typesetter: BreakSuggestions
    /// The text used by the typesetter.
    private let text: NSAttributedString
    /// The original characters, which every source offset indexes.
    private let source: NSString
    /// The layout index at each source boundary, after closing spacers and before opening ones.
    private let layoutOffsets: [Int]
    /// The source positions and owners of the layout-only characters.
    private let offsets: LineTextOffsets
    /// Boundaries at which a line break splits a chip, with the chip's edge advance.
    private let interiors: [Int: Double]

    /// A padded copy of `original`, or nil when it has no inline code.
    init?(_ original: NSAttributedString, spans: [Span], boundaries: GraphemeBoundaries) {
        /// The code spans and pills in source order, with nested spans encountered after their enclosing span.
        let chips = spans.compactMap { span -> (range: Range<Int>, advance: Double)? in
            switch span.kind {
            case .inlineCode: (boundaries.snap(span.range).utf16Range, InlineCodeLayout.advance)
            case .mention: (boundaries.snap(span.range).utf16Range, InlineCodeLayout.pillAdvance)
            default: nil
            }
        }.sorted { ($0.range.lowerBound, -$0.range.upperBound) < ($1.range.lowerBound, -$1.range.upperBound) }
        guard !chips.isEmpty else { return nil }

        /// The original characters, for finding explicit line breaks inside a code span.
        let characters = original.string as NSString
        source = characters

        /// The growing typesetting string and its offset maps.
        var builder = PaddedTextBuilder(copying: original)
        builder.layout.reserveCapacity(original.length + 1)
        builder.source.reserveCapacity(original.length + 2 * chips.count + 1)
        builder.spacers.reserveCapacity(2 * chips.count)
        /// The end of the last code span written.
        var cursor = 0
        /// The chip boundaries that need continuation padding.
        var continuations: [Int: Double] = [:]
        for (range, advance) in chips where range.upperBound > cursor {
            let blank = Self.spacer(advance)
            /// The start of a chip fragment after any preceding fragment or hard break.
            var start = max(cursor, range.lowerBound)
            while start < range.upperBound {
                /// The first hard break after the start, if any.
                let newline = characters.rangeOfCharacter(from: .newlines, range: NSRange(start..<range.upperBound))
                /// The trailing edge of this fragment, just before the hard break.
                let end = newline.location == NSNotFound ? range.upperBound : boundaries.floor(newline.location).utf16Offset
                if end > start {
                    builder.append(original, range: cursor..<start)
                    builder.pad(blank, at: start, owner: start, styleFrom: original, index: start)
                    builder.append(original, range: start..<end)
                    builder.pad(blank, at: end, owner: end - 1, styleFrom: original, index: end - 1)
                    builder.layout[end] = builder.source.count - 1
                    for boundary in (start + 1)..<end { continuations[boundary] = advance }
                    cursor = end
                }
                start = newline.location == NSNotFound ? range.upperBound : boundaries.ceil(newline.location + newline.length).utf16Offset
            }
        }
        builder.append(original, range: cursor..<original.length)
        text = builder.text
        offsets = LineTextOffsets(source: builder.source[...], spacers: builder.spacers)
        layoutOffsets = builder.layout
        interiors = continuations
        typesetter = BreakSuggestions(builder.text)
    }

    /// A blank Core Text run `advance` wide; the object character's width comes from its delegate, like an inline image.
    private static func spacer(_ advance: Double) -> NSAttributedString {
        let blank = NSMutableAttributedString(string: "\u{FFFC}")
        // CTLineDraw visits blank runs too. Leave the drawing context's fill intact for the following glyphs.
        blank.addAttribute(NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String), value: true, range: NSRange(location: 0, length: 1))
        if let delegate = CoreTextBridge.runDelegate(width: advance, ascent: 0, descent: 0) {
            CFAttributedStringSetAttribute(blank as CFMutableAttributedString, CFRange(location: 0, length: 1), kCTRunDelegateAttributeName, delegate)
        }
        return blank
    }

    /// Shapes the next source line. A space inside the chip can no longer hang past the wrap width once the closing
    /// spacer is placed after it, so check the shaped width before accepting the break.
    func shapeLine(start: Int, limit: Int, width: Double, indent: Double, boundaries: GraphemeBoundaries) -> (end: Int, line: CTLine, offsets: LineTextOffsets) {
        /// The first break, using the padded typesetter's wrap suggestion.
        var end = lineEnd(start: start, limit: limit, width: width, indent: indent, boundaries: boundaries)
        /// The end of the first grapheme, which stays on the line even in a column narrower than that grapheme.
        let minimumEnd = boundaries.ceil(start + 1).utf16Offset
        while true {
            /// The candidate line with its complete padding.
            let (shaped, offsets) = line(in: start..<end, indent: indent)
            /// How much of the line exceeds the column, excluding spaces outside the chip.
            let overflow = CoreTextBridge.metrics(of: shaped).width - CTLineGetTrailingWhitespaceWidth(shaped) - width
            guard overflow > 0, end > minimumEnd, offsets.hasSpacer(in: shaped) else {
                return (end, shaped, offsets)
            }
            /// The preceding whole-grapheme boundary.
            let previous = boundaries.floor(end - 1).utf16Offset
            end = lineEnd(start: start, limit: previous, width: width - overflow, indent: indent, boundaries: boundaries)
        }
    }

    /// Suggests a source break with space for both ends of a continued chip.
    private func lineEnd(start: Int, limit: Int, width: Double, indent: Double, boundaries: GraphemeBoundaries) -> Int {
        /// The layout index where this line starts.
        let first = layoutOffsets[start]
        /// The width after allowing for a chip continued from the preceding line.
        let available = width - (interiors[start] ?? 0)
        /// The source end Core Text suggests for this width.
        func suggest(_ width: Double) -> (end: Int, includesClosingSpacer: Bool) {
            /// The number of layout units that fit.
            let count = typesetter.line(from: first, width: max(width, 1), indent: indent)
            /// The snapped end in source coordinates.
            let end = boundaries.lineEnd(start: start, suggestedCount: offsets.source[first + count] - start, limit: limit)
            return (end, layoutOffsets[end] <= first + count || offsets.spacers[layoutOffsets[end] - 1] == nil)
        }
        /// The first break, before allowing for a chip that continues onto the next line.
        var suggestion = suggest(available)
        if let advance = interiors[suggestion.end] {
            suggestion = suggest(available - advance)
        } else if !suggestion.includesClosingSpacer {
            suggestion = suggest(available - InlineCodeLayout.advance)
        }
        return SlashBreaks.end(suggestion.end, start: start, limit: limit, in: source, boundaries: boundaries) {
            let count = typesetter.cluster(from: first, width: max(available, 1), indent: indent)
            return offsets.source[first + count] - start
        }
    }

    /// Creates a line with spacers at any chip edges created by wrapping.
    private func line(in range: Range<Int>, indent: Double) -> (CTLine, LineTextOffsets) {
        /// The range including any spacers at the original chip edges.
        let laidOut = layoutOffsets[range.lowerBound]..<layoutOffsets[range.upperBound]
        /// Whether the first chip continues from the preceding line.
        let opens = interiors[range.lowerBound]
        /// Whether the last chip continues onto the next line.
        let closes = interiors[range.upperBound]
        guard opens != nil || closes != nil else {
            return (CTTypesetterCreateLineWithOffset(typesetter.full, CFRange(laidOut), indent), offsets)
        }

        /// The text and source offsets for this line with its continuation spacers.
        var builder = PaddedTextBuilder()
        if let opens {
            builder.pad(Self.spacer(opens), at: range.lowerBound, owner: range.lowerBound, styleFrom: text, index: laidOut.lowerBound)
        }
        builder.append(text, range: laidOut, using: offsets)
        if let closes {
            builder.pad(Self.spacer(closes), at: range.upperBound, owner: range.upperBound - 1, styleFrom: text, index: laidOut.upperBound - 1)
        }
        // Every character from the original slice already carries its paragraph direction and tab stops.
        /// The line's typesetter, made after inserting its continuation spacers.
        let local = CTTypesetterCreateWithAttributedString(builder.text as CFAttributedString)
        return (
            CTTypesetterCreateLineWithOffset(local, CFRange(location: 0, length: builder.text.length), indent),
            LineTextOffsets(source: builder.source[...], spacers: builder.spacers)
        )
    }
}

/// Assembles a padded string and records where its offsets came from.
private struct PaddedTextBuilder {
    /// Start a typical message from one attributed copy. For long input, append
    /// fragments instead so inserting many chips can't repeatedly move a long tail.
    let text: NSMutableAttributedString
    private let copied: Bool

    init(copying original: NSAttributedString? = nil) {
        if let original, original.length <= 4096 {
            text = NSMutableAttributedString(attributedString: original)
            copied = true
        } else {
            text = NSMutableAttributedString()
            copied = false
        }
    }

    /// The source offset of every layout boundary, including the end.
    var source: [Int] = [0]
    /// The layout offset of each original boundary, including the end.
    var layout: [Int] = [0]
    /// The source character each spacer belongs to, indexed by its layout position.
    var spacers: [Int: Int] = [:]

    /// Appends source text and records the offsets as they shift.
    mutating func append(_ original: NSAttributedString, range: Range<Int>) {
        if !copied, !range.isEmpty {
            text.append(original.attributedSubstring(from: NSRange(range)))
        }
        for offset in range {
            source.append(offset + 1)
            layout.append(source.count - 1)
        }
    }

    /// Appends a slice of the typesetting copy with its existing source offsets.
    mutating func append(_ original: NSAttributedString, range: Range<Int>, using offsets: LineTextOffsets) {
        source[source.count - 1] = offsets.source[range.lowerBound]
        for offset in range {
            spacers[text.length + offset - range.lowerBound] = offsets.spacers[offset]
            source.append(offsets.source[offset + 1])
        }
        text.append(original.attributedSubstring(from: NSRange(range)))
    }

    /// Inserts a blank run owned by the adjacent code character, at an existing source boundary.
    mutating func pad(_ spacer: NSAttributedString, at boundary: Int, owner: Int, styleFrom original: NSAttributedString, index: Int) {
        source[source.count - 1] = boundary
        let position = source.count - 1
        spacers[position] = owner
        text.insert(spacer, at: position)
        source.append(boundary)
        if let style = CFAttributedStringGetAttribute(original as CFAttributedString, index, kCTParagraphStyleAttributeName, nil) {
            CFAttributedStringSetAttribute(
                text as CFMutableAttributedString, CFRange(location: position, length: 1), kCTParagraphStyleAttributeName, style)
        }
    }
}

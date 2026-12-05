package import AppKit

/// Lays a short sentence of styled pieces out on lines of a fixed height, breaking at the spaces between words as
/// Slack's quiet rows and its DM intro do (DESIGN C39, C46): each word goes on the line it fits, a word that does not fit
/// starts the next line, and a piece that may not break (a mention pill, a time) moves to the next line whole; a word
/// or piece wider than a whole line stands alone on its line, cut to the line's width. The rows draw each line's run of
/// one style as one `RowLine`, so the drawn text reads as the sentence does.
///
/// ```swift
/// let flow = InlineFlow(pieces: [.words("Ava Chen and 7 others joined.", .summary), .unbroken("9:03 AM", .secondary, gap: 6)])
/// let laid = flow.lines(width: 300)
/// ```
nonisolated package struct InlineFlow {
    /// One piece of the sentence.
    package enum Piece {
        /// Words in a style, breakable at their spaces.
        case words(String, RowLineStyle)
        /// Text in a style that never breaks, `gap` after what precedes it instead of a space, its text `lead` into the
        /// piece, after room the row fills with a glyph (a room intro's hash or padlock before the room's name).
        case unbroken(String, RowLineStyle, gap: CGFloat, lead: CGFloat = 0)
    }

    /// One laid-out run: text of one style on one line, from `x` (relative to the flow's start), `width` wide.
    package struct Run: Equatable {
        /// The line, from 0.
        package let line: Int
        /// The text.
        package let text: String
        /// Its style.
        package let style: RowLineStyle
        /// Its start from the flow's leading edge.
        package let x: CGFloat
        /// Its measured width, at most the line's.
        package let width: CGFloat
        /// Whether the run is an unbroken piece (a pill), drawn on its own.
        package let unbroken: Bool
        /// The room before the run's text that its piece keeps for a glyph; the text starts `lead` after `x`.
        package let lead: CGFloat
    }

    /// The pieces in reading order.
    package let pieces: [Piece]

    /// A flow of `pieces`.
    package init(pieces: [Piece]) {
        self.pieces = pieces
    }

    /// One token: a word or an unbroken piece, with the space before it.
    private struct Token {
        /// The word or piece.
        let text: String
        /// Its style.
        let style: RowLineStyle
        /// The space before it when it follows something on its line: a space of its font, a piece's gap, or none.
        let space: CGFloat
        /// Whether it is a piece that never breaks.
        let unbroken: Bool
        /// Its measured width, its lead included.
        let width: CGFloat
        /// The room before its text for a glyph.
        let lead: CGFloat
    }

    /// The runs of the sentence on lines `width` wide, and how many lines they take (at least one).
    package func lines(width: CGFloat) -> (runs: [Run], count: Int) {
        let tokens = tokens()
        var runs: [Run] = []
        var line = 0
        var x: CGFloat = 0
        var lineHasText = false
        var current: (text: String, style: RowLineStyle, x: CGFloat, end: CGFloat, unbroken: Bool, lead: CGFloat)?
        func flush() {
            if let open = current {
                runs.append(
                    Run(
                        line: line, text: open.text, style: open.style, x: open.x, width: min(open.end - open.x, max(width - open.x, 0)), unbroken: open.unbroken,
                        lead: open.lead))
            }
            current = nil
        }
        for token in tokens {
            let space = lineHasText ? token.space : 0
            if lineHasText, x + space + token.width > width {
                flush()
                line += 1
                x = 0
                lineHasText = false
            }
            let start = x + (lineHasText ? token.space : 0)
            var end = start + token.width
            if var open = current, open.style == token.style, !open.unbroken, !token.unbroken, lineHasText {
                open.text += (token.space > 0 ? " " : "") + token.text
                // The run is drawn as one string, which the font kerns round its spaces: it ends where that string does,
                // not where its words measured one by one would.
                end = open.x + Self.measure(open.text, font: open.style.font)
                open.end = end
                current = open
            } else {
                flush()
                current = (token.text, token.style, start, end, token.unbroken, token.lead)
            }
            x = end
            lineHasText = true
        }
        flush()
        return (runs, line + 1)
    }

    /// The sentence as tokens: each piece's words, each with the width of a space of its font before it. Widths stay
    /// unrounded, so a piece after many words starts where those words end, never a point on for each word.
    private func tokens() -> [Token] {
        var tokens: [Token] = []
        for piece in pieces {
            switch piece {
            case .words(let text, let style):
                let font = style.font
                let space = Self.spaceWidth(in: font)
                // Words that follow the previous piece with no space between (a full stop after a pill) are glued to it.
                let glued = !tokens.isEmpty && !text.hasPrefix(" ")
                for (index, word) in text.split(separator: " ", omittingEmptySubsequences: true).enumerated() {
                    let before: CGFloat = index == 0 && glued ? 0 : space
                    tokens.append(Token(text: String(word), style: style, space: before, unbroken: false, width: Self.measure(String(word), font: font), lead: 0))
                }
            case .unbroken(let text, let style, let gap, let lead):
                tokens.append(Token(text: text, style: style, space: gap, unbroken: true, width: lead + Self.measure(text, font: style.font), lead: lead))
            }
        }
        return tokens
    }

    /// The width `text` takes in `font` on one line.
    static func measure(_ text: String, font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    /// The width of a space between two words in `font`. A space measured alone is trailing whitespace, which a line
    /// written right to left (an app in Arabic or Hebrew) does not count, so it measured 0 there and the sentence's words
    /// ran together ("BenOrtiz", W13.2's Arabic renders); between two letters it always counts.
    static func spaceWidth(in font: NSFont) -> CGFloat {
        measure("x x", font: font) - measure("xx", font: font)
    }
}

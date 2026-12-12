package import AppKit

/// C40 and DESIGN 3.8.3's text and optional link within the transcript's message column.
nonisolated package struct TranscriptNoticeLayout {
    /// Compact message replacements reserve the link. Explanations retain all their words.
    package enum Flow {
        /// One line in the place the message body would occupy.
        case compact(height: CGFloat)
        /// As many 22 pt lines as the explanation and its remedy need.
        case wrapped
    }

    /// A text fragment in leading-edge coordinates relative to the notice.
    package struct TextLine {
        /// The words on the line.
        package let text: String
        /// The frame the transcript uses for drawing and clipping.
        package let frame: CGRect
        /// The shared baseline for wrapped words and their remedy, if applicable.
        package let baseline: CGFloat?
    }

    /// The inline link occupies the same frame for drawing, focus and hit testing.
    package struct Link {
        /// The action's resolved label.
        package let title: String
        /// The link frame relative to the notice.
        package let frame: CGRect
        /// The baseline shared with words, if applicable.
        package let baseline: CGFloat?
    }

    /// The height of the body line used by message notices.
    package static let bodyLineHeight: CGFloat = 22.5
    /// The space above the history explanation.
    package static let historyGap: CGFloat = 4
    /// The neutral mark's box.
    package static let markSide: CGFloat = 16
    /// The neutral mark's native symbol size.
    package static let symbolSize: CGFloat = 13
    /// The leading space used by the mark and the gap after it.
    package static let markedTextInset: CGFloat = markSide + 4
    /// The space between the words and their action.
    private static let linkGap: CGFloat = 8
    /// The text canvas's extra room at the edge of a text run.
    private static let textAllowance: CGFloat = 1
    /// The native link's extra width around the title.
    private static let linkAllowance: CGFloat = 2
    /// The compact native link sits slightly above its neighbour.
    private static let compactLinkRise: CGFloat = 1.5
    /// The compact native link needs two extra points around the text.
    private static let compactLinkPadding: CGFloat = 2

    /// The body or explanation, with one entry per painted line.
    package let lines: [TextLine]
    /// Present only when the host can offer an action.
    package let link: Link?
    /// The vertical space this notice reserves within the message column.
    package let height: CGFloat

    /// Measures the text and the available link once, including their actual canvas frames.
    package init(text: String, title: String?, textFont: NSFont, linkFont: NSFont, width: CGFloat, flow: Flow) {
        let width = max(width, 0)
        let linkWidth = title.map { min(Self.measure($0, font: linkFont) + Self.linkAllowance, width) } ?? 0
        switch flow {
        case .compact(let lineHeight):
            let textWidth = title == nil ? width : min(Self.measure(text, font: textFont) + Self.textAllowance, max(width - Self.linkGap - linkWidth, 0))
            let linkX = textWidth > 0 ? textWidth + Self.linkGap : 0
            lines = [TextLine(text: text, frame: CGRect(x: 0, y: 0, width: textWidth, height: lineHeight), baseline: nil)]
            link = title.map {
                Link(title: $0, frame: CGRect(x: linkX, y: -Self.compactLinkRise, width: linkWidth, height: lineHeight + Self.compactLinkPadding), baseline: nil)
            }
            height = lineHeight
        case .wrapped:
            let lineHeight = Self.bodyLineHeight
            let ascent = max(textFont.ascender, linkFont.ascender)
            let descent = min(textFont.descender, linkFont.descender)
            let baseline = (lineHeight + ascent + descent) / 2
            let words = Self.wrappedWords(text, font: textFont, width: width)
            lines = words.enumerated().map { index, sentence in
                let top = CGFloat(index) * lineHeight
                return TextLine(text: sentence, frame: CGRect(x: 0, y: top, width: width, height: lineHeight), baseline: top + baseline)
            }
            let lastWidth = words.last.map { Self.measure($0, font: textFont) + Self.textAllowance } ?? 0
            let sharesLine = !words.isEmpty && lastWidth + Self.linkGap + linkWidth <= width
            let linkLine = sharesLine ? words.count - 1 : words.count
            let linkTop = CGFloat(linkLine) * lineHeight
            link = title.map {
                Link(
                    title: $0, frame: CGRect(x: sharesLine ? lastWidth + Self.linkGap : 0, y: linkTop, width: linkWidth, height: lineHeight),
                    baseline: linkTop + baseline)
            }
            height = CGFloat(title == nil ? words.count : max(words.count, linkLine + 1)) * lineHeight
        }
    }

    /// Places a mark on the leading edge of the body's full-height line.
    package static func mark(at origin: CGPoint) -> CGRect {
        CGRect(x: origin.x, y: origin.y + (bodyLineHeight - markSide) / 2, width: markSide, height: markSide)
    }

    /// Wraps with the same font used to paint the line. A long single word can wrap at a grapheme.
    package static func wrappedLines(_ text: String, font: NSFont, width: CGFloat, limit: Int = .max) -> [String] {
        let source = text as NSString
        let typesetter = CTTypesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        var lines: [String] = []
        var start = 0
        while start < source.length {
            // Keep the remainder on the last line so the canvas truncates it with a visible ellipsis.
            if lines.count + 1 == limit {
                lines.append(source.substring(from: start))
                break
            }
            let proposed = CTTypesetterSuggestLineBreak(typesetter, start, Double(max(width - 2, 1)))
            let count = proposed > 0 ? proposed : source.rangeOfComposedCharacterSequence(at: start).length
            let words = source.substring(with: NSRange(location: start, length: count))
            lines.append(words.trimmingCharacters(in: .whitespacesAndNewlines))
            start += count
        }
        return lines
    }

    /// Wraps at a space. A word wider than the column keeps its own line.
    package static func wrappedWords(_ text: String, font: NSFont, width: CGFloat) -> [String] {
        var lines: [String] = []
        var current = ""
        for word in text.split(separator: " ") {
            let candidate = current.isEmpty ? String(word) : current + " " + word
            if current.isEmpty || measure(candidate, font: font) + textAllowance <= width {
                current = candidate
            } else {
                lines.append(current)
                current = String(word)
            }
        }
        if !current.isEmpty {
            lines.append(current)
        }
        return lines
    }

    /// Measures a run in the same font used by the transcript canvas.
    private static func measure(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}

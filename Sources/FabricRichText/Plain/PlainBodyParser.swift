/// Turns a plain `body` into a document: a newline is a line break, a blank line separates paragraphs, links
/// and mentions are detected, and nothing else is interpreted (ES 1.7.4; the receiving side never reads
/// `body` as Markdown, RENDER-03).
///
/// Spaces are kept exactly as sent. CRLF and CR count as newlines. A line holding only whitespace counts as
/// blank.
///
/// ```swift
/// PlainBodyParser.document(from: "one\ntwo\n\nthree")   // paragraph [one, br, two], paragraph [three]
/// ```
enum PlainBodyParser {
    /// The document of a plain body.
    static func document(from body: String) -> RichDocument {
        // Most messages are one line. Still scan that line for links, mentions and blank bodies.
        if !body.utf8.contains(UInt8(ascii: "\n")), !body.utf8.contains(UInt8(ascii: "\r")) {
            if body.utf8.allSatisfy(HTMLBytes.isWhitespace) { return .empty }
            return RichDocument(blocks: [.paragraph(LinkScanner.inlines(in: body))])
        }
        let lines = body.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" })
        var blocks: [RichBlock] = []
        var paragraph: [Substring] = []
        var blankLines = 0
        for line in lines {
            if line.utf8.allSatisfy(HTMLBytes.isWhitespace) {
                appendParagraph(paragraph, to: &blocks)
                paragraph.removeAll()
                blankLines += 1
            } else {
                if !blocks.isEmpty, blankLines > 1 {
                    blocks.append(contentsOf: repeatElement(.paragraph([]), count: blankLines - 1))
                }
                blankLines = 0
                paragraph.append(line)
            }
        }
        appendParagraph(paragraph, to: &blocks)
        return RichDocument(blocks: blocks)
    }

    /// Adds a paragraph of `lines`, joined by line breaks, when there are any.
    private static func appendParagraph(_ lines: [Substring], to blocks: inout [RichBlock]) {
        guard !lines.isEmpty else {
            return
        }
        let inlines = lines.enumerated().flatMap { index, line in
            (index == 0 ? [] : [RichInline.lineBreak]) + LinkScanner.inlines(in: String(line))
        }
        blocks.append(.paragraph(inlines))
    }
}

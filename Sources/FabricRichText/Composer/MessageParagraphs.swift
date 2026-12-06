package import FabricCore

/// A composer newline moves to the next line. HTML blocks already give that boundary visual
/// separation. Keep the authored blank-line count in the Matrix body and use block markup for the
/// first blank line around a block. Extra blank lines remain explicit in HTML.
package enum MessageParagraphs {
    /// One nonempty block and the empty plain lines before it. Code and quote interiors are opaque.
    private struct Section {
        /// Content ending this gap.
        let block: RichBlock
        /// Empty plain lines preceding the content.
        let blanks: Int
    }

    /// The HTML-facing document. A single blank beside a list, heading, quote or code block
    /// is expressed by the block boundary itself. Repeated blanks still get their own lines.
    package static func forDisplay(_ draft: RichDocument) -> RichDocument {
        var blocks: [RichBlock] = []
        for section in sections(draft, splitParagraphs: true) {
            blocks.append(contentsOf: repeatElement(.paragraph([]), count: max(0, section.blanks - 1)))
            blocks.append(section.block)
        }
        return RichDocument(blocks: blocks)
    }

    /// Reopens a displayed message. The effective revision's fallback supplies only blank-line
    /// counts. All words, links, list nesting, mentions and styles come from the sanitised document.
    /// When a client supplies an unrelated summary, keep the HTML's paragraph boundaries.
    /// A `pasted` document from another app keeps only the empty lines it spells out, as Slack lands one, and drops
    /// the break that ends a block, which HTML never draws.
    package static func forEditing(_ document: RichDocument, body: UserText?, pasted: Bool = false) -> RichDocument {
        let document = pasted ? withoutClosingBreaks(document) : document
        let parts = sections(document, splitParagraphs: false)
        guard parts.count > 1 else { return document }
        let source = (body?.revealForDisplay() ?? "").split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }
        var blanksBeforeLine: [Int] = []
        var blanks = 0
        for line in source {
            if line.allSatisfy({ $0 == " " || $0 == "\t" }) {
                blanks += 1
            } else {
                blanksBeforeLine.append(blanks)
                blanks = 0
            }
        }
        // Matrix fallbacks can contain Markdown delimiters and link destinations. Count logical
        // lines, including fence and list markers, without comparing those spellings or importing text.
        let counts = parts.map {
            PlainProjection.text(of: RichDocument(blocks: [$0.block]), for: .outgoingBody, names: NoMentionNames())
                .revealForDisplay().split(separator: "\n").count
        }
        let aligned = counts.allSatisfy { $0 > 0 } && counts.reduce(0, +) == blanksBeforeLine.count
        var blocks: [RichBlock] = []
        var line = 0
        for (index, section) in parts.enumerated() {
            if index > 0 {
                let explicitGap = section.blanks > 0 ? section.blanks + 1 : 0
                let gap = aligned ? max(explicitGap, blanksBeforeLine[line]) : section.blanks + (pasted ? 0 : 1)
                blocks.append(contentsOf: repeatElement(.paragraph([]), count: gap))
            }
            blocks.append(section.block)
            line += counts[index]
        }
        return RichDocument(blocks: blocks)
    }

    /// `document` without the single line break that ends a nonempty paragraph.
    private static func withoutClosingBreaks(_ document: RichDocument) -> RichDocument {
        RichDocument(blocks: document.blocks.map { block in
            guard case .paragraph(let content) = block, content.last == .lineBreak, content.count > 1,
                content[content.count - 2] != .lineBreak
            else {
                return block
            }
            return .paragraph(Array(content.dropLast()))
        })
    }

    /// Collects empty lines from either side of a boundary, including a run consisting only of
    /// empty lines between two different kinds of block. Inline breaks inside prose stay in place.
    private static func sections(_ document: RichDocument, splitParagraphs: Bool) -> [Section] {
        var result: [Section] = []
        var pending = 0
        for block in document.blocks {
            guard case .paragraph(let content) = block else {
                result.append(Section(block: block, blanks: pending))
                pending = 0
                continue
            }
            // Single breaks stay within prose. A run of two starts another paragraph and
            // accounts for one blank line per additional break.
            var words: [RichInline] = []
            var breaks = 0
            for inline in content {
                if inline == .lineBreak {
                    breaks += 1
                    continue
                }
                if words.isEmpty {
                    pending += breaks
                } else if breaks == 1 || !splitParagraphs {
                    words.append(contentsOf: repeatElement(.lineBreak, count: breaks))
                } else if breaks > 1 {
                    result.append(Section(block: .paragraph(words), blanks: pending))
                    words = []
                    pending = breaks - 1
                }
                words.append(inline)
                breaks = 0
            }
            if words.isEmpty {
                pending += breaks + 1
            } else {
                result.append(Section(block: .paragraph(words), blanks: pending))
                pending = breaks
            }
        }
        return result
    }
}

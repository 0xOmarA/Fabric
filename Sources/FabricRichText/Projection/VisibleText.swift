internal import FabricCore

/// The text a document shows, with the same structure in composer and timeline projections.
package enum VisibleText {
    /// The visible text of a document, with maths as source.
    package static func of(_ document: RichDocument) -> String {
        projected(document, reading: .source, target: nil).text
    }

    /// The source projection of inline content. A line break is a newline.
    package static func of(_ inlines: [RichInline]) -> String {
        text(of: inlines, reading: .source, target: nil).text
    }

    /// Excerpts use the visible maths fallback and leave spoiler contents concealed.
    package static func shown(of document: RichDocument) -> String {
        projected(document, reading: .shown, target: nil).text
    }

    /// The same visible text with UTF-16 ranges only for actual pills naming the given target.
    package static func shown(of document: RichDocument, marking target: MentionTarget) -> (text: String, mentions: [Range<Int>]) {
        let passage = projected(document, reading: .shown, target: target)
        return (passage.text, passage.mentions)
    }

    /// `name` as a mention pill shows it: with its "@", added where the pill's text has none.
    package static func atName(_ name: String) -> String {
        name.isEmpty || name.hasPrefix("@") ? name : "@" + name
    }

    /// A projected passage and its marked ranges, measured before any display truncation.
    private struct Passage {
        /// The visible text.
        let text: String
        /// The UTF-16 ranges of the requested mention target.
        let mentions: [Range<Int>]

        /// One fragment with no marked range unless it is a visible pill.
        init(_ text: String, marked: Bool = false) {
            self.text = text
            mentions = marked && !text.isEmpty ? [0..<text.utf16.count] : []
        }

        /// Joins strings while keeping the marked ranges in the same coordinate system.
        init(joining passages: [Passage], with separator: String = "") {
            if passages.allSatisfy({ $0.mentions.isEmpty }) {
                self.init(passages.map(\.text).joined(separator: separator))
                return
            }
            var result = ""
            var ranges: [Range<Int>] = []
            var offset = 0
            for (index, passage) in passages.enumerated() {
                if index > 0 {
                    result += separator
                    offset += separator.utf16.count
                }
                let start = offset
                ranges.append(contentsOf: passage.mentions.map { ($0.lowerBound + start)..<($0.upperBound + start) })
                result += passage.text
                offset += passage.text.utf16.count
            }
            self.init(text: result, mentions: ranges)
        }

        /// A combined passage whose ranges already index its final text.
        private init(text: String, mentions: [Range<Int>]) {
            self.text = text
            self.mentions = mentions
        }
    }

    /// Joins the document's visible lines in the chosen projection.
    private static func projected(_ document: RichDocument, reading: Reading, target: MentionTarget?) -> Passage {
        Passage(joining: lines(of: document.blocks, reading: reading, target: target), with: "\n")
    }

    /// The lines of blocks. Math, table cells and list items keep their existing separators.
    private static func lines(of blocks: [RichBlock], reading: Reading, target: MentionTarget?) -> [Passage] {
        blocks.flatMap { block -> [Passage] in
            switch block {
            case .paragraph(let content), .heading(_, let content): [text(of: content, reading: reading, target: target)]
            case .maths(let source, let fallback):
                switch reading {
                case .source: [Passage(source.revealForDisplay())]
                case .shown:
                    switch MathsDisplay.of(source: source, fallback: fallback) {
                    case .fallback(let blocks): lines(of: blocks, reading: reading, target: target)
                    case .source(let source): [Passage(source.revealForDisplay())]
                    }
                }
            case .quote(let blocks): lines(of: blocks, reading: reading, target: target)
            case .codeBlock(_, let code): [Passage(code.revealForDisplay())]
            case .list(let style, let items):
                items.enumerated().flatMap { offset, item in
                    var content = lines(of: item, reading: reading, target: target)
                    if case .shown = reading, let index = content.firstIndex(where: { !$0.text.isEmpty }) {
                        let prefix = switch style {
                        case .bulleted: "•\u{00a0}"
                        case .numbered(let start): start.displayMarker(at: offset)
                        }
                        content[index] = Passage(joining: [Passage(prefix), content[index]])
                    }
                    return content
                }
            case .table(let table):
                (table.header + table.body).map { row in
                    Passage(joining: row.cells.map { cell in
                        Passage(joining: lines(of: cell.content, reading: reading, target: target), with: " ")
                    }, with: "\t")
                }
            case .details(let summary, let body): [text(of: summary, reading: reading, target: target)] + lines(of: body, reading: reading, target: target)
            case .rule: []
            }
        }
    }

    /// The visible text and marks of inline content in source order.
    private static func text(of inlines: [RichInline], reading: Reading, target: MentionTarget?) -> Passage {
        Passage(joining: inlines.map { text(of: $0, reading: reading, target: target) })
    }

    /// Keeps mention identity through the same projection that flattens ordinary styles and links.
    private static func text(of inline: RichInline, reading: Reading, target: MentionTarget?) -> Passage {
        switch inline {
        case .text(let text): Passage(text.revealForDisplay())
        case .mention(let mention, let children, _):
            if mention == target {
                // The marked mention reads as the transcript draws its pill, "@name" (A149: the Mentions card said
                // "Paper Fox" where the conversation said "@Paper Fox").
                Passage(Self.atName(text(of: children, reading: reading, target: nil).text), marked: true)
            } else {
                text(of: children, reading: reading, target: target)
            }
        case .spoiler(let reason, let children):
            switch reading {
            case .source: text(of: children, reading: reading, target: target)
            case .shown: Passage(SpoilerFallback.text(for: reason))
            }
        case .styled(_, let children), .link(_, let children), .colored(_, let children):
            text(of: children, reading: reading, target: target)
        case .inlineImage(_, let alt, _): Passage(alt.revealForDisplay())
        case .maths(let source, let fallback):
            switch reading {
            case .source: Passage(source.revealForDisplay())
            case .shown:
                switch MathsDisplay.of(source: source, fallback: fallback) {
                case .fallback(let inlines): text(of: inlines, reading: reading, target: target)
                case .source(let source): Passage(source.revealForDisplay())
                }
            }
        case .lineBreak: Passage("\n")
        }
    }
}

/// Source and display use different words for maths, lists and spoilers.
private enum Reading {
    /// The text being edited.
    case source
    /// Text for summaries, quotes and other surfaces without a reveal action.
    case shown
}

internal import FabricCore

/// The text a timeline row draws as plain text, in the pieces a keyword alert's marked words can come from
/// (`messages/025`): one piece per line of the document's laid-out text, nothing a reply's fallback held (the document
/// has none, `RichContent`), and nothing the row draws as anything but its own characters.
///
/// The row lays out a message with every `details` block closed, draws a pill as its member's name, an inline picture
/// or a typeset formula as an object, and a spoiler under a cover. So a closed `details` body, a block formula, a pill,
/// a spoiler, an inline picture and inline maths give no text, and a piece that meets one of them inline loses the
/// partial word at that edge, because whether that word ends there is only known once the row has drawn it. A word a
/// keyword rule matches inside a piece is therefore drawn whole, at the push rules' word boundaries, in the row's text,
/// where the body marks it; a keyword found only in what is left out (the fallback above a reply, a pill, a spoiler)
/// gives no word, and the row draws the highlight badge instead (`MentionsOfYou.badge`).
///
/// ```swift
/// let pieces = MarkableText.pieces(of: RichContent.document(for: reply)) // ["ok"], the fallback "> <@x> deploy" gone
/// ```
package enum MarkableText {
    /// The pieces of `document`'s drawn text, in document order; a piece with no word character is left out.
    package static func pieces(of document: RichDocument) -> [String] {
        var collector = PieceCollector()
        collector.blocks(document.blocks)
        return collector.pieces
    }

    /// Whether `character` is a word character of the push rules' glob matching, `[A-Za-z0-9_]` (`push_rules.md`).
    package static func isWordCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || character == "_")
    }
}

/// One walk of a document collecting its pieces.
private struct PieceCollector {
    /// The pieces closed so far.
    var pieces: [String] = []
    /// The piece being written.
    private var open = ""
    /// Whether the open piece starts right after content that gives no text, so its first partial word goes.
    private var gluedStart = false

    /// Collects the pieces of `blocks`; each block's text starts a new piece.
    mutating func blocks(_ blocks: [RichBlock]) {
        for block in blocks {
            switch block {
            case .paragraph(let content), .heading(_, let content):
                line(content)
            case .quote(let inner):
                self.blocks(inner)
            case .codeBlock(_, let code):
                append(code.revealForDisplay())
                close(gluedEnd: false)
            case .list(_, let items):
                for item in items {
                    self.blocks(item)
                }
            case .table(let table):
                if case .present(let caption) = table.caption {
                    line(caption)
                }
                for cell in (table.header + table.body).flatMap(\.cells) {
                    self.blocks(cell.content)
                }
            case .details(let summary, _):
                // The timeline lays out every `details` block closed (`DetailsDisclosure.allCollapsed`): only the
                // summary is drawn.
                line(summary)
            case .maths, .rule:
                break
            }
        }
    }

    /// Collects `content` as one line of its own.
    private mutating func line(_ content: [RichInline]) {
        inlines(content)
        close(gluedEnd: false)
    }

    /// Collects inline content into the open piece.
    private mutating func inlines(_ content: [RichInline]) {
        for inline in content {
            switch inline {
            case .text(let text):
                append(text.revealForDisplay())
            case .styled(_, let children), .link(_, let children), .colored(_, let children):
                inlines(children)
            case .mention, .spoiler, .inlineImage, .maths:
                close(gluedEnd: true)
                gluedStart = true
            case .lineBreak:
                close(gluedEnd: false)
            }
        }
    }

    /// Adds `text` to the open piece; a line separator in it closes the piece, as the row draws it on a line of its own.
    private mutating func append(_ text: String) {
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)[...]
        guard let first = lines.popFirst() else {
            return
        }
        open += first
        for line in lines {
            close(gluedEnd: false)
            open = String(line)
        }
    }

    /// Closes the open piece. When it starts or (with `gluedEnd`) ends against content that gives no text, the word
    /// characters at that edge go.
    private mutating func close(gluedEnd: Bool) {
        var piece = open[...]
        if gluedStart {
            piece = piece.drop(while: MarkableText.isWordCharacter)
        }
        if gluedEnd {
            while let last = piece.last, MarkableText.isWordCharacter(last) {
                piece = piece.dropLast()
            }
        }
        if piece.contains(where: MarkableText.isWordCharacter) {
            pieces.append(String(piece))
        }
        open = ""
        gluedStart = false
    }
}

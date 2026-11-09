internal import FabricCore
package import FabricProtocol
internal import FabricRichText
internal import Foundation

/// The words of a room's topic as the About tab shows them (3.13.2), with the bold and italic runs of its `text/html`
/// rendering (`m.room.topic`'s `m.topic`, spec v1.15), as Slack's topic card sets "on track" in bold
/// (`channel-header/039`). A topic without an HTML rendering, or one whose HTML holds no words, is its plain text with
/// no runs. The HTML goes through the one content pipeline (`RichContent`), off the main actor, inside the details read.
///
/// ```swift
/// let shown = DetailsTopicText.text(of: RoomTopicContent(json: view))   // "Launch Oct 14 on track", bold 14..<22
/// ```
nonisolated package enum DetailsTopicText {
    /// The topic's shown words and their emphasis.
    package static func text(of content: RoomTopicContent) -> (text: String, emphasis: [DetailsEmphasis]) {
        let plain = content.plainText
        guard let html = content.richTopic?.text?.first(where: { $0.mimeType == "text/html" })?.body else {
            return (plain, [])
        }
        var builder = Builder()
        builder.blocks(RichContent.document(html: html).blocks)
        let text = builder.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, builder.text.hasPrefix(text) else {
            return text.isEmpty ? (plain, []) : (text, [])
        }
        return (text, builder.emphasis.filter { $0.location + $0.length <= (text as NSString).length })
    }

    /// Collects the words and their runs, in UTF-16 offsets.
    private struct Builder {
        /// The words so far.
        var text = ""
        /// The bold and italic runs so far.
        var emphasis: [DetailsEmphasis] = []

        /// The words of `blocks`, one line each.
        mutating func blocks(_ blocks: [RichBlock]) {
            for block in blocks {
                if !text.isEmpty, !text.hasSuffix("\n") {
                    text += "\n"
                }
                switch block {
                case .paragraph(let inlines), .heading(_, let inlines):
                    self.inlines(inlines, bold: false, italic: false)
                case .quote(let children), .maths(_, let children):
                    self.blocks(children)
                case .list(_, let items):
                    items.forEach { self.blocks($0) }
                case .details(let summary, let body):
                    self.inlines(summary, bold: false, italic: false)
                    self.blocks(body)
                case .codeBlock, .table, .rule:
                    text += PlainProjection.text(of: RichDocument(blocks: [block]), for: .searchIndex, names: NoMentionNames()).revealForDisplay()
                }
            }
        }

        /// The words of `inlines`, in bold or italic where a style above says so.
        mutating func inlines(_ inlines: [RichInline], bold: Bool, italic: Bool) {
            for inline in inlines {
                switch inline {
                case .text(let words):
                    append(words.revealForDisplay(), bold: bold, italic: italic)
                case .styled(.bold, let children):
                    self.inlines(children, bold: true, italic: italic)
                case .styled(.italic, let children):
                    self.inlines(children, bold: bold, italic: true)
                case .styled(_, let children), .link(_, let children), .mention(_, let children, _), .colored(_, let children),
                    .spoiler(_, let children), .maths(_, let children):
                    self.inlines(children, bold: bold, italic: italic)
                case .inlineImage(_, let alt, _):
                    append(alt.revealForDisplay(), bold: bold, italic: italic)
                case .lineBreak:
                    text += "\n"
                }
            }
        }

        /// Appends `words`, noting their run when styled.
        private mutating func append(_ words: String, bold: Bool, italic: Bool) {
            let location = (text as NSString).length
            text += words
            let length = (words as NSString).length
            guard bold || italic, length > 0 else {
                return
            }
            if let last = emphasis.last, last.location + last.length == location, last.bold == bold, last.italic == italic {
                emphasis[emphasis.count - 1] = DetailsEmphasis(location: last.location, length: last.length + length, bold: bold, italic: italic)
            } else {
                emphasis.append(DetailsEmphasis(location: location, length: length, bold: bold, italic: italic))
            }
        }
    }
}

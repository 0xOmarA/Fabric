internal import AppKit
internal import FabricPresentation
internal import FabricSearch

/// Text marked where it matches (3.6.3): matched words on `searchMatchFill` behind `searchMatchText`, Semibold; what is
/// marked is what matched (`SearchMarks`), never a fragment inside another word.
nonisolated enum SearchMarking {
    /// `text` in `attributes`, with the ranges matching `marks` under `rule` marked.
    static func marked(
        _ text: String, marks: [String], rule: SearchMarkRule = .message, attributes: [NSAttributedString.Key: Any], bold: NSFont
    ) -> NSAttributedString {
        let marked = NSMutableAttributedString(string: text, attributes: attributes)
        let query = marks.joined(separator: " ")
        for range in SearchMarks.ranges(in: text, query: query, rule: rule) {
            let span = NSRange(range, in: text)
            marked.addAttributes(
                [.backgroundColor: FabricColor.color(.searchMatchFill), .foregroundColor: FabricColor.color(.searchMatchText), .font: bold], range: span)
        }
        return marked
    }

    /// A conversation's name for `query` (DESIGN 3.6.2, 3.6.3): its matched word beginnings marked (`SearchMarkRule.name`),
    /// and, when nothing in the name matched and an address did (the directory offered it by its address), that
    /// address after it in `addressColour`, its local part's match marked.
    static func conversationName(
        _ conversation: SearchConversation, query: String, attributes: [NSAttributedString.Key: Any], bold: NSFont, addressColour: NSColor
    ) -> NSAttributedString {
        let title = NSMutableAttributedString(attributedString: marked(conversation.name, marks: [query], rule: .name, attributes: attributes, bold: bold))
        guard let address = conversation.matchedAddress(for: query) else {
            return title
        }
        var quiet = attributes
        quiet[.foregroundColor] = addressColour
        let local = SearchConversation.localPart(of: address)
        title.append(NSAttributedString(string: "  ", attributes: quiet))
        title.append(marked(local, marks: [query], rule: .name, attributes: quiet, bold: bold))
        title.append(NSAttributedString(string: String(address.dropFirst(local.count)), attributes: quiet))
        return title
    }
}

/// A label of one line, tail-truncated, drawing no background.
@MainActor
func searchLabel(_ font: NSFont, lines: Int = 1) -> NSTextField {
    let label = NSTextField(labelWithString: "")
    label.font = font
    label.maximumNumberOfLines = lines
    label.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
    label.cell?.truncatesLastVisibleLine = true
    label.drawsBackground = false
    label.isSelectable = false
    return label
}

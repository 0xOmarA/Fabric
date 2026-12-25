internal import AppKit
package import FabricComponents
internal import FabricPresentation
internal import FabricSearch
internal import FabricTextLayout

/// Text marked where it matches (3.6.3): matched words on `searchMatchFill` behind `searchMatchText`, Semibold, or in
/// `bold` alone as Slack's ⌘K flyout marks them; what is marked is what matched (`SearchMarks`), never a fragment inside
/// another word.
nonisolated enum SearchMarking {
    /// `text` in `attributes`, with the ranges matching `marks` under `rule` marked, on the match fill when `fills`.
    static func marked(
        _ text: String, marks: [String], rule: SearchMarkRule = .message, attributes: [NSAttributedString.Key: Any], bold: NSFont, fills: Bool = true
    ) -> NSAttributedString {
        let marked = NSMutableAttributedString(string: text, attributes: attributes)
        let query = marks.joined(separator: " ")
        for range in SearchMarks.ranges(in: text, query: query, rule: rule) {
            let span = NSRange(range, in: text)
            if fills {
                marked.addAttributes(
                    [.backgroundColor: FabricColor.color(.searchMatchFill), .foregroundColor: FabricColor.color(.searchMatchText), .font: bold], range: span)
            } else {
                marked.addAttribute(.font, value: bold, range: span)
            }
        }
        return marked
    }

    /// A conversation's name for `query` (DESIGN 3.6.2, 3.6.3): its matched word beginnings marked (`SearchMarkRule.name`),
    /// and, when nothing in the name matched and an address did (the directory offered it by its address), that
    /// address after it in `addressColour`, its local part's match marked.
    static func conversationName(
        _ conversation: SearchConversation, query: String, attributes: [NSAttributedString.Key: Any], bold: NSFont, addressColour: NSColor, fills: Bool = true
    ) -> NSAttributedString {
        let title = NSMutableAttributedString(
            attributedString: marked(conversation.name, marks: [query], rule: .name, attributes: attributes, bold: bold, fills: fills))
        guard let address = conversation.matchedAddress(for: query) else {
            return title
        }
        var quiet = attributes
        quiet[.foregroundColor] = addressColour
        let local = SearchConversation.localPart(of: address)
        title.append(NSAttributedString(string: "  ", attributes: quiet))
        title.append(marked(local, marks: [query], rule: .name, attributes: quiet, bold: bold, fills: fills))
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

/// The backing plate for a result, its attachment, or its loading placeholder.
@MainActor
func searchResultPlate(attachment: Bool = false, onDraw: @escaping () -> Void = {}) -> SearchResultPlateView {
    SearchResultPlateView(
        radius: attachment ? SearchPageMetrics.fileCardRadius : SearchPageMetrics.cardRadius, stroke: SearchPageMetrics.cardStroke,
        selectedStroke: SearchPageMetrics.cardSelectedStroke, onDraw: onDraw
    ) { appearance, state in
        let look = DesignAppearance(appearance)
        let tint: ColourRole? = switch state {
        case .resting: nil
        case .hovered: attachment ? nil : .searchCardHover
        case .selected: .selectedCardTint
        case .pressed: .rowPressed
        }
        // A file card keeps its fill under the pointer and lightens its edge, as Slack's does.
        let edge: ColourRole = switch state {
        case .selected: .accent
        case .hovered where attachment: .searchFileCardEdgeHover
        case .resting, .hovered, .pressed: attachment ? .searchFileCardEdge : .searchCardEdge
        }
        return SearchResultPlateView.Look(
            fill: FabricColor.resolved(attachment ? .cardBackground : .searchCardFill, in: look).color,
            tint: tint.map { FabricColor.resolved($0, in: look).color },
            edge: FabricColor.resolved(edge, in: look).color)
    }
}

/// The count pills under a result's text, in the page's palette.
@MainActor
package func searchResultPills() -> SearchResultPillsView {
    let pill = SearchPageMetrics.pill
    return SearchResultPillsView(
        padding: pill.padding, glyphSide: SearchPageMetrics.card.pillGlyph, glyphGap: pill.glyphGap, pillGap: pill.gap, emojiWidth: pill.emoji
    ) { appearance in
        let look = DesignAppearance(appearance)
        return SearchResultPillsView.Look(
            fill: FabricColor.resolved(.cardBackground, in: look).color, edge: FabricColor.resolved(.searchCardEdge, in: look).color,
            ink: FabricColor.resolved(.searchSecondaryText, in: look).color, link: FabricColor.resolved(.link, in: look).color,
            font: FabricFont.font(size: 12, weight: .regular, design: .standard),
            emojiFont: NSFont(name: "AppleColorEmoji", size: 13) ?? FabricFont.font(size: 13, weight: .regular, design: .standard))
    }
}

/// A result status label in its metadata font and current palette.
@MainActor
func searchResultBadge() -> SearchResultBadge {
    let font = FabricFont.font(size: SearchPageMetrics.resultBadgeFont, weight: .semibold, design: .standard)
    return SearchResultBadge(font: font, radius: SearchPageMetrics.resultBadgeRadius) { appearance in
        let look = DesignAppearance(appearance)
        return (FabricColor.resolved(.tileFill, in: look).color, FabricColor.resolved(.metaText, in: look).color)
    }
}

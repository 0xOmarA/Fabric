internal import AppKit
internal import FabricPresentation
internal import FabricCore

/// The row's interaction lines (DESIGN.md C49, C52, C53): the reply context and quote, the reaction pills and the
/// replies bar, configured from the row's header and laid out with `RowInteractionsLayout`, so the row draws exactly the
/// lines its height counted.
extension TimelineRowView {
    /// Shows the reply, reactions and replies of `configuration`'s item.
    func configureInteractions(_ configuration: TimelineRowConfiguration) {
        let item = configuration.item
        let header = TimelineRowHeader.header(of: item.content)
        let interactive = TimelineRowMetrics.drawsInteractions(item)
        if interactive, case .to(let quote) = item.content.reply {
            let words = ReplyQuoteText.of(quote, context: configuration.context)
            replyContext.show(words)
            replyQuote.show(quote.originalAbove ? nil : words)
        } else {
            replyContext.show(nil)
            replyQuote.show(nil)
        }
        if interactive, let header, !header.reactions.isEmpty {
            pills.isHidden = false
            pills.show(header.reactions, gating: ReactionGating.of(configuration.context), hovering: hovering)
        } else {
            pills.isHidden = true
            pills.show([], gating: ReactionGating.of(configuration.context), hovering: false)
        }
        if interactive, let header, case .root(let replies, _) = header.thread {
            repliesBar.isHidden = false
            let inItsCard = configuration.context.thread == .thread(root: header.event)
            repliesBar.show(replies: replies, summary: header.replies, style: inItsCard ? .divider : .bar)
        } else {
            repliesBar.isHidden = true
        }
    }

    /// Frames the interaction views: the context after the sender's name (a one-line row's line), the quote under the
    /// name row, the pills and the replies bar under the body.
    func layoutInteractions(nameTop: CGFloat, bodyBottom: CGFloat, textWidth: CGFloat, configuration: TimelineRowConfiguration) {
        let item = configuration.item
        let inset = TimelineRowMetrics.leadingInset
        if !replyContext.isHidden, let lead = Self.leadingText(of: configuration) {
            let nameWidth = ceil((lead.text as NSString).size(withAttributes: [.font: lead.font]).width)
            let x = inset + nameWidth + FabricMetric[.timeToContext]
            let available = max(textWidth - TimelineRowLines.timeWidth - (x - inset), 0)
            replyContext.frame = CGRect(x: x, y: nameTop, width: min(replyContext.fittingWidth, available), height: TimelineRowMetrics.headerHeight)
        }
        if !replyQuote.isHidden {
            replyQuote.frame = CGRect(
                x: inset, y: nameTop + TimelineRowMetrics.headerHeight + 1, width: min(textWidth, MetricToken.readableMeasure.numbers[0]),
                height: RowInteractionsLayout.quoteHeight)
        }
        var cursor = bodyBottom
        if !pills.isHidden, let header = TimelineRowHeader.header(of: item.content) {
            cursor += RowInteractionsLayout.reactionsAbove
            let height = RowInteractionsLayout.reactionsHeight(of: header.reactions, textWidth: textWidth)
            pills.frame = CGRect(x: inset, y: cursor, width: textWidth, height: height)
            cursor += height
        }
        if !repliesBar.isHidden {
            cursor += RowInteractionsLayout.repliesAbove
            repliesBar.frame = CGRect(x: inset - 3, y: cursor, width: min(textWidth + 3, RepliesBarView.hoverLimit), height: RowInteractionsLayout.repliesHeight)
        }
    }

    /// The text the reply context follows and its font: a message's sender, or a one-line row's line.
    private static func leadingText(of configuration: TimelineRowConfiguration) -> (text: String, font: NSFont)? {
        let item = configuration.item
        if TimelineRowMetrics.kind(of: item) == .compact {
            return (TimelineText.summary(of: item.content, context: configuration.context), NSFont.systemFont(ofSize: NSFont.systemFontSize))
        }
        guard let header = TimelineRowHeader.header(of: item.content) else {
            return nil
        }
        return (TimelineText.sender(header.senderLabel).revealForDisplay(), NSFont.boldSystemFont(ofSize: NSFont.systemFontSize))
    }

    /// Hands `interaction` to the timeline.
    func interact(_ interaction: RowInteraction, anchor: NSView?) {
        guard let configuration else {
            return
        }
        configuration.handler?.interact(interaction, on: configuration.item, anchor: anchor)
    }

    /// The reply's context or quote was clicked: the timeline scrolls to the original and flashes it; a reply to someone
    /// the account blocked leads nowhere (DESIGN.md 3.9).
    func showOriginal() {
        guard let quote = openableQuote else {
            return
        }
        interact(.showOriginal(quote.event), anchor: nil)
    }

    /// The quote of the row's rich reply when it leads to its original: a reply row shown with its context (with or
    /// without the quote line), whose original is not from someone the account blocked.
    var openableQuote: ReplyQuote? {
        guard let configuration, case .to(let quote) = configuration.item.content.reply, let words = replyContext.words, words.opensOriginal else {
            return nil
        }
        return quote
    }

}

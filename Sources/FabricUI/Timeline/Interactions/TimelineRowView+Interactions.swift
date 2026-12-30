internal import AppKit
internal import FabricComponents
internal import FabricPresentation
internal import FabricCore

/// The row's interaction lines (DESIGN.md C49, C52, C53): the reply context and quote, the reaction pills and the
/// replies bar, configured from the row's header and laid out with `RowInteractionsLayout`, so the row draws exactly the
/// lines its height counted.
extension TimelineRowView {
    /// Shows the reply, reactions and replies of `configuration`'s item.
    func configureInteractions(_ configuration: TimelineRowConfiguration, reactionMotion: MotionSetting?) {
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
            pills.show(
                header.reactions, gating: ReactionGating.of(configuration.context), hovering: hovering,
                locale: configuration.context.locale, motion: reactionMotion)
        } else {
            pills.isHidden = true
            pills.show([], gating: ReactionGating.of(configuration.context), hovering: false)
        }
        if interactive, let header, case .root(let replies, _) = header.thread {
            repliesBar.isHidden = false
            let inItsCard = RowInteractionsLayout.dividesReplies(header, in: configuration.context.thread)
            repliesBar.show(
                replies: replies, summary: header.replies, style: inItsCard ? .divider : .bar,
                rootDay: header.day, today: configuration.context.today, photos: configuration.photos)
        } else {
            repliesBar.isHidden = true
        }
    }

    /// The width the reply context takes after the name row's time (`nameRowEnd`): what it needs, up to the text column's
    /// end less `badgeRoom` and `contextToBadge`, which the badge slot after it takes.
    func replyContextWidth(after nameRowEnd: CGFloat, textWidth: CGFloat, badgeRoom: CGFloat) -> CGFloat {
        guard !replyContext.isHidden else {
            return 0
        }
        let x = nameRowEnd + FabricMetric.timeToContext
        let reserved = badgeRoom > 0 ? FabricMetric.contextToBadge + badgeRoom : 0
        return min(replyContext.fittingWidth, max(TimelineRowMetrics.textLeading + textWidth - x - reserved, 0))
    }

    /// Frames the interaction views: the context `contextWidth` wide after the name row's time (`nameRowEnd`, where the
    /// row's name and time end), the quote under the name row, the pills and the replies bar under the body
    /// (`bodyBottom`), all in the text column.
    func layoutInteractions(
        nameTop: CGFloat, nameRowEnd: CGFloat, contextWidth: CGFloat, bodyBottom: CGFloat, textWidth: CGFloat, reactions: ReactionLayout?, nameHeight: CGFloat,
        identityHeight: CGFloat
    ) {
        let inset = TimelineRowMetrics.textLeading
        if !replyContext.isHidden {
            replyContext.frame = CGRect(x: nameRowEnd + FabricMetric.timeToContext, y: nameTop, width: contextWidth, height: nameHeight)
        }
        if !replyQuote.isHidden {
            replyQuote.frame = CGRect(
                x: inset, y: nameTop + nameHeight + identityHeight + TimelineRowMetrics.headerToBody,
                width: min(textWidth, 820), height: RowInteractionsLayout.quoteHeight)
        }
        var cursor = bodyBottom
        if let reactions, !pills.isHidden {
            cursor += RowInteractionsLayout.reactionsAbove
            pills.frame = CGRect(x: inset, y: cursor, width: reactions.width, height: reactions.height)
            pills.place(reactions)
            cursor += reactions.height + RowInteractionsLayout.reactionsBelow
        }
        let overhang = ReplySummaryLayout.leadingInset
        highlightFrame = nil
        if !repliesBar.isHidden, repliesBar.style == .divider {
            // Slack's thread pane starts the count under the avatar's edge and runs the rule almost to the pane's edge.
            cursor += RowInteractionsLayout.dividerAbove
            let start = TimelineRowMetrics.leadingInset - overhang
            let end = contentWidth - RowInteractionsLayout.dividerTrailing
            repliesBar.frame = CGRect(x: start, y: cursor, width: max(end - start, 0), height: RowInteractionsLayout.dividerHeight)
            // The root is the card's first row: its fill takes in the band above it and stops above the divider.
            let top = -ThreadCardTokens.rowsTop
            highlightFrame = CGRect(x: 0, y: top, width: bounds.width, height: max(cursor - RowInteractionsLayout.rootFillGap - top, 0))
        } else if !repliesBar.isHidden {
            cursor += RowInteractionsLayout.repliesAbove
            repliesBar.frame = CGRect(
                x: inset - overhang, y: cursor, width: min(textWidth + overhang, RepliesBarView.hoverLimit), height: RowInteractionsLayout.repliesHeight)
        }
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
    func showOriginal(anchor: NSView? = nil) {
        guard let quote = openableQuote else {
            return
        }
        interact(.showOriginal(quote.event), anchor: anchor)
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

package import FabricCore
package import FabricMedia
package import FabricPresentation
internal import FabricProtocol
internal import FabricStore
internal import FabricStrings
internal import FabricSync
package import AppKit
package import FabricComponents

/// The geometry of transcript rows (DESIGN C40, C45, C46, 3.12; ES 1.8.5): every row's height follows from its kind,
/// its place in its sender's run and, for text rows, the measured text height, so the table's `heightOfRow` is
/// arithmetic over a cache lookup and the cell frames its subviews by hand with the same numbers.
///
/// A row is Slack's message row, measured from Slack's own 2x captures (`messages/012`, `013`, `008`) and its gutter
/// (`c-message_kit__gutter--nested`, padded 8 pt by 16 pt): a 16 pt margin, the 36 pt avatar column, an 8 pt gap, then
/// the text column, which starts 60 pt from the card's leading edge and stops 16 pt before the trailing edge, as wide
/// as the card allows. Every message has 4 pt above and below its text, which Slack sets 15 pt on 22.5 pt lines (the
/// reference Slack, 2026-12-05); the first row of a run carries the 22.5 pt name row and the avatar 8 pt from its top,
/// so a one-line message that starts a run is 53 pt tall and a one-line continuation 30.5 pt. A sent or read message has nothing under it, as in Slack (its
/// delivery and readers are in its More actions menu), and typing lives outside the table, so receipts and typing never
/// change a row's height (PERF-15); only a message that fails to send grows by its failure line, once.
nonisolated package enum TimelineRowMetrics {
    /// The card's leading edge to the avatar column: Slack's 16 pt gutter.
    package static let leadingInset = FabricMetric[.space16]
    /// The avatar's side.
    package static let avatarSide: CGFloat = 36
    /// The avatar column to the text column.
    package static let avatarGap: CGFloat = 8
    /// The card's leading edge to the text column.
    package static let textLeading: CGFloat = leadingInset + avatarSide + avatarGap
    /// The text column's trailing margin: Slack's 16 pt gutter.
    package static let trailingInset = FabricMetric[.space16]
    /// Space above the text of a run's first row: the name row starts here.
    package static let runTop: CGFloat = 4
    /// The top of a run's first row to its avatar.
    package static let avatarTop: CGFloat = 8
    /// Space below the last block of a row.
    package static let runBottom: CGFloat = 4
    /// Space above a continuation row.
    package static let continuationTop: CGFloat = 4
    /// The name row: the sender's name and the time, one body line tall.
    package static let headerHeight: CGFloat = 22.5
    /// The pinned label over a pinned message's name row (Slack's "Pinned by you"), which moves the row down.
    package static let pinnedLabelHeight: CGFloat = 20
    /// The pinned label's baseline from the row's top.
    package static let pinnedLabelBaseline: CGFloat = 18.25
    /// The name row to the body.
    package static let headerToBody: CGFloat = 0
    /// A one-line body drawn by the row itself (a decryption state, a location, a poll's question).
    package static let noticeHeight = TranscriptNoticeLayout.bodyLineHeight
    /// Space above the file name line over media.
    package static let fileNameAbove: CGFloat = 0
    /// The file name line over media.
    package static let fileNameHeight: CGFloat = 19
    /// Space above media.
    package static let mediaAbove: CGFloat = 4
    /// Space under a picture or video, which Slack's gallery leaves over the row's own padding.
    package static let mediaBelow: CGFloat = 4
    /// Space above a failed message's line.
    package static let failureAbove: CGFloat = 4
    /// A failed message's line.
    package static let failureHeight = DeliveryFeedbackLayout.lineHeight
    /// A quiet system row: removals, calls, collapsed runs of membership changes: 8 pt above and below a 20 pt line
    /// (`messages/013`, `008`). A single room change is a sender row (`TimelineRowKind.roomChange`).
    package static let compactHeight: CGFloat = 36
    /// A gap row with its pill.
    package static let gapHeight: CGFloat = 40
    /// A day divider: the band whose hairline runs 20 pt from its top, with 20 pt under it (`messages/012`).
    package static let daySeparatorHeight = FabricMetric[.dateDivider]
    /// The New line: a rule on the boundary between two messages, which takes no room of its own in Slack (`messages/010`),
    /// so the row is the rule's 1 pt and its label overhangs it.
    package static let readMarkerHeight: CGFloat = 1
    /// The conversation intro at the top of history: Slack's (`owner/02`, `messages/052`), 24 pt above the 100 pt avatar,
    /// 20 pt on the sentence line, 6 pt on the encryption line and 20 pt below.
    package static let introHeight: CGFloat = 210
    /// The intro's sides: Slack's foreword is padded 20 pt, 4 pt inside the messages' 16 pt gutter.
    package static let introInset = FabricMetric[.space20]
    /// The intro's avatar (Slack's 100 pt).
    package static let introAvatarSide: CGFloat = 100
    /// An invitation's intro portrait (DESIGN 3.15.2, C39's room intro: 72 pt).
    package static let invitationAvatarSide = FabricMetric[.introAvatar]
    /// An invitation's intro: the row's top to the portrait, and the encryption line (or the invited line) to the row's
    /// bottom (`introInsets`, 20 and 12).
    package static let invitationInsets = (top: MetricToken.introInsets.numbers[0], bottom: MetricToken.introInsets.numbers[1])
    /// An invitation's intro: portrait to title 12, title to the invited line 4, that line to the encryption line 6 (C39).
    package static let invitationGaps = (title: FabricMetric[.space12], body: FabricMetric[.space4], encryption: FabricMetric[.space6])
    /// The intro row's top to its avatar.
    package static let introAvatarTop: CGFloat = 24
    /// A direct conversation intro's avatar to its sentence's 22 pt line (`owner/02`: the sentence's baseline 31 pt under
    /// the avatar).
    package static let introSentenceGap: CGFloat = 14
    /// A direct conversation intro's text to its View Profile button (`owner/02`: 22.5 pt from the sentence's baseline).
    package static let introButtonGap: CGFloat = 17
    /// The View Profile button (`owner/02`: 36 pt).
    package static let introButtonHeight: CGFloat = 36
    /// Space under a direct conversation intro's last part (`owner/02`: the button's bottom 60 pt over the day divider's
    /// hairline, which sits 20 pt into its band).
    package static let directIntroBottom: CGFloat = 40
    /// The narrowest text column, so a very narrow window still lays out.
    package static let narrowestText: CGFloat = 40

    /// The width of a row's text column in a table of `width`: from the text column to 16 pt before the trailing edge,
    /// as Slack's messages run, with no measure of their own.
    package static func textWidth(inTableOf width: CGFloat) -> CGFloat {
        max(width - textLeading - trailingInset, narrowestText)
    }

    /// The width of the intro's column in a card whose rows' text column is `textWidth` wide: the card less the intro's
    /// 20 pt sides.
    package static func introWidth(textWidth: CGFloat) -> CGFloat {
        textLeading + textWidth + trailingInset - 2 * introInset
    }

    /// The kind of `item`'s row, which decides its cell and its height rule.
    package static func kind(of item: TimelineItem) -> TimelineRowKind {
        switch item.content {
        case .message: .message
        case .outgoing: .echo
        case .media(let media) where media.kind == .file || media.kind == .audio: .file
        case .media(let media): .media(MediaReservation.box(for: media.media.info?.size ?? .absent))
        // A location whose `geo_uri` reads as a position is a card like a file's; any other shows its description alone.
        case .location(let location) where LocationCard(location) != nil: .file
        case .poll: .poll
        case .location, .awaitingDecryption, .undecryptable, .unsupported, .fromUnverifiedDevice: .notice
        case .gap, .windowEdge: .gap
        case .daySeparator: .daySeparator
        case .readMarker: .readMarker
        case .boundary(.roomStart): .intro
        case .stateChange: .roomChange
        case .call, .verificationRequest, .collapsedRun, .redacted, .boundary(.visibilityLimit): .compact
        }
    }

    /// Whether `call` starts a call, which draws Slack's call row (`huddles/038`) rather than a quiet line.
    package static func isCallStart(_ call: CallItem) -> Bool {
        switch call.event {
        case .invited, .ignored: true
        case .answered, .ended, .rejected: false
        }
    }

    /// A file or audio card (DESIGN C42, `fileCard`), Slack's file card's width.
    package static let fileCardWidth: CGFloat = 328
    /// The file card's height.
    package static let fileCardHeight: CGFloat = 67

    /// The height of the file name line over media with the space above it; a sticker has none (DESIGN C42).
    package static func fileNameLine(of item: TimelineItem) -> CGFloat {
        if case .media(let media) = item.content, media.kind == .sticker {
            return 0
        }
        return fileNameAbove + fileNameHeight
    }

    /// The largest box media take in a row (DESIGN C42): images and video fit inside 360 x 360 pt.
    package static let mediaBox: CGFloat = 360

    /// The size `box` takes in a row whose text column is `textWidth` wide: scaled down to fit inside the `limit` square
    /// (the 360 pt one unless a smaller is asked for) and inside the column, keeping its aspect; never scaled up. A thread
    /// card or a narrow window narrows the column, and the picture follows it, as Slack's does, instead of running past the
    /// card's edge.
    package static func fitted(_ box: DisplayBox, textWidth: CGFloat, within limit: CGFloat = mediaBox) -> CGSize {
        let width = CGFloat(max(box.width, 1))
        let height = CGFloat(max(box.height, 1))
        let widest = max(min(limit, textWidth.rounded(.down)), 1)
        let scale = min(1, limit / max(width, height), widest / width)
        return CGSize(width: min(max((width * scale).rounded(), 1), widest), height: max((height * scale).rounded(), 1))
    }

    /// The frame an echo's media reserves (DESIGN C42): a picture's box fitted to 360 pt and to the text column, as its
    /// placed row will draw it, or a file's 360 x 60 pt chip, within the text column.
    package static func echoMediaSize(of media: EchoMedia, textWidth: CGFloat) -> CGSize {
        switch media {
        case .visual(let size): fitted(MediaReservation.box(for: size), textWidth: textWidth)
        case .file: CGSize(width: min(fileCardWidth, textWidth), height: fileCardHeight)
        }
    }

    /// The C40 sender line scales with the sender and timestamp fonts, to the half point, as the body's lines do.
    package static func nameLineHeight(at scale: TranscriptScale) -> CGFloat {
        TextScaling.roundedToHalf(headerHeight * scale.factor)
    }

    /// The room above a run's first row's name row and avatar: the pinned label's on a pinned message, none elsewhere.
    package static func lead(of item: TimelineItem, scale: TranscriptScale = .standard) -> CGFloat {
        guard item.placement.run == .first, TimelineRowHeader.header(of: item.content)?.pinned.isPinned == true else {
            return 0
        }
        switch kind(of: item) {
        case .message, .media, .file, .notice, .poll: return TextScaling.roundedToHalf(pinnedLabelHeight * scale.factor)
        case .echo, .roomChange, .compact, .intro, .gap, .daySeparator, .readMarker: return 0
        }
    }

    /// The top of a message row's content: below the name row on a run's first row, at the top on a continuation, and
    /// below a rich reply's quote when it shows one.
    package static func contentTop(of item: TimelineItem, scale: TranscriptScale = .standard) -> CGFloat {
        let quote = drawsInteractions(item) ? RowInteractionsLayout.quoteHeight(of: item.content.reply) : 0
        switch item.placement.run {
        case .first: return lead(of: item, scale: scale) + runTop + nameLineHeight(at: scale) + headerToBody + quote
        case .continuation: return continuationTop + quote
        }
    }

    /// Whether `item`'s row draws its reply context and quote, reaction pills and replies bar (DESIGN.md C49, C52, C53):
    /// messages and media, and the one-line rows that may answer, be reacted to or root a thread: locations and polls
    /// (C52: replies of every content kind carry the context and quote), and a removed message, whose removal row keeps a
    /// root's replies bar (3.9, "Root removed").
    package static func drawsInteractions(_ item: TimelineItem) -> Bool {
        switch item.content {
        case .message, .media, .location, .poll, .redacted, .fromUnverifiedDevice: true
        case .outgoing, .call, .verificationRequest, .stateChange, .collapsedRun, .awaitingDecryption, .undecryptable, .unsupported, .gap, .windowEdge,
            .boundary, .daySeparator, .readMarker:
            false
        }
    }

    /// Measures the row and its reaction strip at the column width used by the text, in `thread`'s timeline.
    package static func measure(
        of item: TimelineItem, textHeight: Double, textWidth: CGFloat, intro: TranscriptIntroState = .unknown, locale: Locale = .autoupdatingCurrent,
        today: TranscriptToday = .unknown, previews: CGFloat = 0, historyKeys: HistoryKeysLine? = nil, scale: TranscriptScale = .standard,
        pollVoting: PollVoting = .denied, thread: ThreadSelection = .main, mediaBox: CGFloat = mediaBox
    ) -> TimelineRowMeasurement {
        let reactions = reactionLayout(of: item, textWidth: textWidth)
        let interactions = interactionsHeight(of: item, reactions: reactions, in: thread)
        let blocks = interactions + failureBlock(of: item, textWidth: textWidth)
        let measured = heightOfRow(
            of: item, textHeight: textHeight, textWidth: textWidth, intro: intro, locale: locale, today: today, previews: previews,
            historyKeys: historyKeys, blocks: blocks, interactions: interactions, scale: scale, pollVoting: pollVoting, mediaBox: mediaBox, thread: thread)
        return TimelineRowMeasurement(height: measured, textWidth: textWidth, blocksHeight: blocks, reactions: reactions)
    }

    /// Reports the row height without retaining its placement geometry.
    package static func height(
        of item: TimelineItem, textHeight: Double, textWidth: CGFloat, intro: TranscriptIntroState = .unknown, locale: Locale = .autoupdatingCurrent,
        previews: CGFloat = 0, historyKeys: HistoryKeysLine? = nil, scale: TranscriptScale = .standard
    ) -> CGFloat {
        measure(of: item, textHeight: textHeight, textWidth: textWidth, intro: intro, locale: locale, previews: previews, historyKeys: historyKeys, scale: scale).height
    }

    /// The body and the measured footer together give the row's total height.
    private static func heightOfRow(
        of item: TimelineItem, textHeight: Double, textWidth: CGFloat, intro: TranscriptIntroState, locale: Locale, today: TranscriptToday,
        previews: CGFloat, historyKeys: HistoryKeysLine?, blocks: CGFloat, interactions: CGFloat, scale: TranscriptScale, pollVoting: PollVoting,
        mediaBox: CGFloat, thread: ThreadSelection
    ) -> CGFloat {
        switch kind(of: item) {
        case .message:
            return eventHeight(of: item, body: CGFloat(textHeight) + previews, blocks: blocks, scale: scale)
        case .echo:
            if case .outgoing(let echo) = item.content, case .notice(let title, let text) = SendingState(echo) {
                return eventHeight(of: item, body: TimelineRowLines.noticeHeight(title: title, text: text, textWidth: textWidth), blocks: blocks, scale: scale)
            }
            guard case .outgoing(let echo) = item.content, let media = echo.media else {
                return eventHeight(of: item, body: CGFloat(textHeight), blocks: blocks, scale: scale)
            }
            // Files on their way take a caption line in the stored picture's name slot, and no text.
            let caption = SendingState.filesCaption(of: echo) != nil
            let text: CGFloat = caption ? fileNameAbove + fileNameHeight : media == .file ? 0 : CGFloat(textHeight)
            return eventHeight(of: item, body: text + mediaAbove + echoMediaSize(of: media, textWidth: textWidth).height, blocks: blocks, scale: scale)
        case .notice:
            let history = historyKeys.map { TranscriptNoticeLayout.historyGap + TimelineRowLines.historyLayout($0, width: textWidth).height } ?? 0
            return eventHeight(of: item, body: noticeHeight + history, blocks: blocks, scale: scale)
        case .roomChange:
            return eventHeight(of: item, body: CGFloat(textHeight), blocks: blocks, scale: scale)
        case .media(let box):
            let media = fileNameLine(of: item) + mediaAbove + fitted(box, textWidth: textWidth, within: mediaBox).height + mediaBelow
            return eventHeight(of: item, body: media, blocks: blocks, scale: scale)
        case .file:
            let height: CGFloat
            if case .location(let item) = item.content, let location = LocationCard(item) {
                height = TimelineRowLines.locationCardHeight(location, textWidth: textWidth, locale: locale)
            } else {
                height = fileCardHeight
            }
            return eventHeight(of: item, body: mediaAbove + height, blocks: blocks, scale: scale)
        case .poll:
            guard case .poll(let poll) = item.content else {
                return eventHeight(of: item, body: noticeHeight, blocks: blocks, scale: scale)
            }
            return eventHeight(of: item, body: mediaAbove + PollCard.height(of: poll, textWidth: textWidth, voting: pollVoting), blocks: blocks, scale: scale)
        case .compact:
            if case .call(let call) = item.content, isCallStart(call) {
                // A call's start is Slack's call row: its 36 pt tile from the avatar's top, as a run's first row.
                return avatarTop + avatarSide + runBottom
            }
            guard case .redacted = item.content else {
                // A sentence longer than the column wraps onto further 20 pt lines (`TimelineRowLines.systemRow`).
                let extra = CGFloat(TimelineRowLines.systemLineCount(of: item, textWidth: textWidth) - 1) * TimelineRowLines.compactLine
                return compactHeight + extra + interactions
            }
            return max(compactBodyBottom(of: item, in: thread) + interactions + runBottom, tombstoneTop(of: item, in: thread) + avatarSide + runBottom)
        case .intro: return TimelineRowLines.introHeight(of: intro, textWidth: textWidth, locale: locale, today: today)
        case .gap: return gapHeight
        case .daySeparator: return daySeparatorHeight
        case .readMarker: return readMarkerHeight
        }
    }

    /// The height of a message row whose body is `body` tall: the top of its content, the body, the blocks under it
    /// and the bottom space; a run's first row is at least as tall as its avatar.
    private static func eventHeight(of item: TimelineItem, body: CGFloat, blocks: CGFloat, scale: TranscriptScale) -> CGFloat {
        let height = contentTop(of: item, scale: scale) + body + blocks + runBottom
        switch item.placement.run {
        case .first: return max(height, lead(of: item, scale: scale) + avatarTop + avatarSide + runBottom)
        case .continuation: return height
        }
    }

    /// Whether `item` is an own message that was blocked or failed, which shows the failure line under it wherever it
    /// sits (DESIGN 3.12.1).
    private static func failed(_ item: TimelineItem) -> Bool {
        if SendingFixes.heldWords(of: item) != nil {
            return true
        }
        guard case .outgoing(let echo) = item.content else {
            return false
        }
        if case .tooLate = echo.deleteRefused {
            return true
        }
        if SendingState.transcriptWait(for: echo) != nil {
            return true
        }
        return SendingState(echo).isFailure
    }

    /// The reaction strip for this item, when the row draws one.
    static func reactionLayout(of item: TimelineItem, textWidth: CGFloat) -> ReactionLayout? {
        guard drawsInteractions(item), let header = TimelineRowHeader.header(of: item.content) else {
            return nil
        }
        return RowInteractionsLayout.reactions(header.reactions, textWidth: textWidth)
    }

    /// The items under the body in `thread`'s timeline, using the already measured reaction strip.
    static func interactionsHeight(of item: TimelineItem, reactions: ReactionLayout?, in thread: ThreadSelection = .main) -> CGFloat {
        guard drawsInteractions(item), let header = TimelineRowHeader.header(of: item.content) else {
            return 0
        }
        return RowInteractionsLayout.footerHeight(of: header, reactions: reactions, in: thread)
    }

    /// The height of the blocks under a message's body in `thread`'s timeline, including its failure state.
    static func blocksHeight(of item: TimelineItem, reactions: ReactionLayout?, textWidth: CGFloat, in thread: ThreadSelection = .main) -> CGFloat {
        interactionsHeight(of: item, reactions: reactions, in: thread) + failureBlock(of: item, textWidth: textWidth)
    }

    /// Fits any visible failure actions into the row's footer measure.
    private static func failureBlock(of item: TimelineItem, textWidth: CGFloat) -> CGFloat {
        guard failed(item) else { return 0 }
        var failure = SendingFixes.heldWords(of: item)
        var quiet: String?
        if case .outgoing(let echo) = item.content {
            if case .failure(let words) = SendingState(echo) {
                failure = words
            } else if case .tooLate = echo.deleteRefused {
                quiet = L10n.timelineDeleteRefused()
            } else {
                quiet = SendingState.transcriptWait(for: echo)
            }
        }
        if let failure {
            return failureAbove + TimelineRowLines.deliveryLayout(failure, fixes: SendingFixes.of(item), width: textWidth).height
        }
        // A held or delayed action's line wraps as the failure line does, and the row is as tall as its lines.
        return failureAbove + (quiet.map { TimelineRowLines.quietLayout($0, width: textWidth).height } ?? failureHeight)
    }

    /// Where a one-line row's line ends, under which its reactions and replies bar go: a removed message's under its 36 pt
    /// tile, beside whose middle its sentence sits (Slack's tombstone puts "1 reply" below the tile, `messages/020`), every
    /// other system row's under its 36 pt band.
    package static func compactBodyBottom(of item: TimelineItem, in thread: ThreadSelection = .main) -> CGFloat {
        if case .redacted = item.content {
            return tombstoneTop(of: item, in: thread) + avatarSide + (isCardTombstone(item, in: thread) ? cardTombstoneDividerDrop : 0)
        }
        return compactHeight
    }

    /// How much higher a removed root sits in its own thread card: Slack's tombstone drops the root's extra top padding.
    package static let cardTombstoneRise: CGFloat = 8
    /// How much further below its tile a removed root's "N replies" divider sits than under a message's last line.
    package static let cardTombstoneDividerDrop: CGFloat = 3

    /// The top of a removed message's tile in `thread`'s timeline.
    package static func tombstoneTop(of item: TimelineItem, in thread: ThreadSelection) -> CGFloat {
        isCardTombstone(item, in: thread) ? avatarTop - cardTombstoneRise : avatarTop
    }

    /// Whether `item` is a removed root shown at the top of its own thread card.
    static func isCardTombstone(_ item: TimelineItem, in thread: ThreadSelection) -> Bool {
        guard case .redacted = item.content, let header = TimelineRowHeader.header(of: item.content) else {
            return false
        }
        return RowInteractionsLayout.dividesReplies(header, in: thread)
    }
}

/// The height and footer the table and its row view use for the same layout pass.
nonisolated package struct TimelineRowMeasurement: Equatable {
    /// The height of the row. An editor cover can replace it while editing.
    package var height: CGFloat
    /// The width the table gave the text column.
    package let textWidth: CGFloat
    /// The height of the reactions, replies bar, and failure line together.
    let blocksHeight: CGFloat
    /// The reaction capsules and labels, ready to place and paint.
    let reactions: ReactionLayout?

    /// Measures a standalone row with no footer by default.
    package init(height: CGFloat, textWidth: CGFloat, blocksHeight: CGFloat = 0, reactions: ReactionLayout? = nil) {
        self.height = height
        self.textWidth = textWidth
        self.blocksHeight = blocksHeight
        self.reactions = reactions
    }
}

/// The cell kinds of the timeline: rows of one kind share a reusable cell.
nonisolated package enum TimelineRowKind: Hashable {
    /// A text, notice, emote or server notice with its name row.
    case message
    /// The user's own message on its way.
    case echo
    /// An image, video or sticker with the box it reserves.
    case media(DisplayBox)
    /// A file, an audio clip or a location, drawn as a card.
    case file
    /// A message whose one-line body the row draws: a decryption state, an unsupported event, a location without a
    /// position this app reads.
    case notice
    /// A poll's card (DESIGN C44).
    case poll
    /// A room change, as Slack draws one (`messages/029`, `033`, `034`): the actor's avatar, name and time, and the
    /// change in grey at the body's size, wrapping as a message's text does.
    case roomChange
    /// A quiet system row: a collapsed run of membership changes, a call, a verification request, a removed message.
    case compact
    /// The conversation intro at the top of history.
    case intro
    /// A gap with its fill state.
    case gap
    /// A day divider.
    case daySeparator
    /// The New line.
    case readMarker

    /// The reuse identifier of the kind's cell.
    package var reuseIdentifier: NSUserInterfaceItemIdentifier {
        switch self {
        case .message: NSUserInterfaceItemIdentifier("timeline.message")
        // A message on its way and the message sent are one row (DC 12.6): one cell, so the row keeps its view when the
        // server's event takes the echo's place (owner 2026-11-17: the view made again drew an empty body for a frame).
        case .echo: NSUserInterfaceItemIdentifier("timeline.message")
        case .media: NSUserInterfaceItemIdentifier("timeline.media")
        case .file: NSUserInterfaceItemIdentifier("timeline.file")
        case .notice: NSUserInterfaceItemIdentifier("timeline.notice")
        case .poll: NSUserInterfaceItemIdentifier("timeline.poll")
        case .roomChange: NSUserInterfaceItemIdentifier("timeline.roomChange")
        case .compact: NSUserInterfaceItemIdentifier("timeline.compact")
        case .intro: NSUserInterfaceItemIdentifier("timeline.intro")
        case .gap: NSUserInterfaceItemIdentifier("timeline.gap")
        case .daySeparator: NSUserInterfaceItemIdentifier("timeline.day")
        case .readMarker: NSUserInterfaceItemIdentifier("timeline.readMarker")
        }
    }
}

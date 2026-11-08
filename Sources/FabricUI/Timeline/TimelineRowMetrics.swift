package import FabricMedia
package import FabricPresentation
internal import FabricProtocol
internal import FabricStore
package import AppKit

/// The geometry of transcript rows (DESIGN C40, C45, C46, C48; ES 1.8.5): every row's height follows from its kind,
/// its place in its sender's run and, for text rows, the measured text height, so the table's `heightOfRow` is
/// arithmetic over a cache lookup and the cell frames its subviews by hand with the same numbers.
///
/// A row is Slack's message row: a 20 pt margin, the 36 pt avatar column, a 12 pt gap, then the text column, which
/// starts 68 pt from the card's leading edge and stops at the readable measure or 20 pt before the trailing edge. The
/// first row of a run carries the avatar and the name row; a continuation carries its body only. The status line is
/// reserved on the newest own message and typing lives outside the table, so neither ever changes a row's height
/// (PERF-15).
nonisolated package enum TimelineRowMetrics {
    /// The card's leading edge to the avatar column.
    package static let leadingInset: CGFloat = 20
    /// The avatar's side.
    package static let avatarSide: CGFloat = 36
    /// The avatar column to the text column.
    package static let avatarGap: CGFloat = 12
    /// The card's leading edge to the text column.
    package static let textLeading: CGFloat = leadingInset + avatarSide + avatarGap
    /// The text column's trailing margin.
    package static let trailingInset: CGFloat = 20
    /// The widest text column (`readableMeasure`, DESIGN 2.5).
    package static let readableMeasure: CGFloat = 820
    /// Space above the first row of a run.
    package static let runTop: CGFloat = 6
    /// Space below the last block of a row.
    package static let runBottom: CGFloat = 5
    /// Space above a continuation row.
    package static let continuationTop: CGFloat = 2
    /// The name row: the sender's name and the time.
    package static let headerHeight: CGFloat = 20
    /// The name row to the body.
    package static let headerToBody: CGFloat = 1
    /// A one-line body drawn by the row itself (a decryption state, a location, a poll's question).
    package static let noticeHeight: CGFloat = 20
    /// Space above the file name line over media.
    package static let fileNameAbove: CGFloat = 2
    /// The file name line over media.
    package static let fileNameHeight: CGFloat = 18
    /// Space above media.
    package static let mediaAbove: CGFloat = 4
    /// Space above the reactions line.
    package static let reactionsAbove: CGFloat = 6
    /// One line of 24 pt reaction pills.
    package static let reactionsHeight: CGFloat = 24
    /// Between two lines of reaction pills.
    package static let reactionLineGap: CGFloat = 4
    /// Space above the replies bar.
    package static let threadAbove: CGFloat = 4
    /// The replies bar.
    package static let threadHeight: CGFloat = 26
    /// Space above the status line.
    package static let statusAbove: CGFloat = 4
    /// The status line.
    package static let statusHeight: CGFloat = 16
    /// A system row: state changes, removals, calls, collapsed runs.
    package static let compactHeight: CGFloat = 26
    /// A gap row with its pill.
    package static let gapHeight: CGFloat = 40
    /// A day divider: the band whose centre carries the hairline and the pill.
    package static let daySeparatorHeight: CGFloat = 32
    /// The day divider's pill.
    package static let datePillHeight: CGFloat = 24
    /// The New line.
    package static let readMarkerHeight: CGFloat = 20
    /// The conversation intro at the top of history.
    package static let introHeight: CGFloat = 164
    /// The intro's avatar.
    package static let introAvatarSide: CGFloat = 64
    /// The narrowest text column, so a very narrow window still lays out.
    package static let narrowestText: CGFloat = 40

    /// The width of a row's text column in a table of `width`: up to the readable measure, ending 20 pt before the
    /// trailing edge when the card is narrower.
    package static func textWidth(inTableOf width: CGFloat) -> CGFloat {
        max(min(width - textLeading - trailingInset, readableMeasure), narrowestText)
    }

    /// The kind of `item`'s row, which decides its cell and its height rule.
    package static func kind(of item: TimelineItem) -> TimelineRowKind {
        switch item.content {
        case .message: .message
        case .outgoing: .echo
        case .media(let media) where media.kind == .file || media.kind == .audio: .file
        case .media(let media): .media(MediaReservation.box(for: media.media.info?.size ?? .absent))
        case .location, .poll, .awaitingDecryption, .undecryptable, .unsupported: .notice
        case .gap: .gap
        case .daySeparator: .daySeparator
        case .readMarker: .readMarker
        case .boundary(.roomStart): .intro
        case .call, .verificationRequest, .stateChange, .collapsedRun, .redacted, .boundary(.visibilityLimit): .compact
        }
    }

    /// A file or audio card (DESIGN C42, `fileCard`): 360 x 60 pt.
    package static let fileCardWidth: CGFloat = 360
    /// The file card's height.
    package static let fileCardHeight: CGFloat = 60

    /// The height of the file name line over media with the space above it; a sticker has none (DESIGN C42).
    package static func fileNameLine(of item: TimelineItem) -> CGFloat {
        if case .media(let media) = item.content, media.kind == .sticker {
            return 0
        }
        return fileNameAbove + fileNameHeight
    }

    /// The largest box media take in a row (DESIGN C42): images and video fit inside 360 x 360 pt.
    package static let mediaBox: CGFloat = 360

    /// The size `box` takes in a row: scaled down to fit inside the 360 pt square, keeping its aspect; never scaled up.
    package static func fitted(_ box: DisplayBox) -> CGSize {
        let scale = min(1, mediaBox / CGFloat(max(box.width, box.height, 1)))
        return CGSize(width: (CGFloat(box.width) * scale).rounded(), height: (CGFloat(box.height) * scale).rounded())
    }

    /// The frame an echo's media reserves (DESIGN C42): a picture's box fitted to 360 pt, as its placed row will draw it,
    /// or a file's 360 x 60 pt chip, within the text column.
    package static func echoMediaSize(of media: EchoMedia, textWidth: CGFloat) -> CGSize {
        switch media {
        case .visual(let size): fitted(MediaReservation.box(for: size))
        case .file: CGSize(width: min(fileCardWidth, textWidth), height: fileCardHeight)
        }
    }

    /// The top of a message row's content: below the name row on a run's first row, at the top on a continuation.
    package static func contentTop(of item: TimelineItem) -> CGFloat {
        switch item.placement.run {
        case .first: runTop + headerHeight + headerToBody
        case .continuation: continuationTop
        }
    }

    /// The height of reaction pills on `lines` lines.
    package static func reactionsHeight(lines: Int) -> CGFloat {
        lines > 0 ? CGFloat(lines) * reactionsHeight + CGFloat(lines - 1) * reactionLineGap : 0
    }

    /// The height of `item`'s row whose text, if it carries any, is `textHeight` tall in a text column of `textWidth`
    /// (the reaction pills wrap at it).
    package static func height(of item: TimelineItem, textHeight: Double, textWidth: CGFloat) -> CGFloat {
        switch kind(of: item) {
        case .message:
            return eventHeight(of: item, body: CGFloat(textHeight), textWidth: textWidth)
        case .echo:
            guard case .outgoing(let echo) = item.content, let media = echo.media else {
                return eventHeight(of: item, body: CGFloat(textHeight), textWidth: textWidth)
            }
            let text: CGFloat = media == .file ? 0 : CGFloat(textHeight)
            return eventHeight(of: item, body: text + mediaAbove + echoMediaSize(of: media, textWidth: textWidth).height, textWidth: textWidth)
        case .notice:
            return eventHeight(of: item, body: noticeHeight, textWidth: textWidth)
        case .media(let box):
            return eventHeight(of: item, body: fileNameLine(of: item) + mediaAbove + fitted(box).height, textWidth: textWidth)
        case .file:
            return eventHeight(of: item, body: mediaAbove + fileCardHeight, textWidth: textWidth)
        case .compact: return compactHeight
        case .intro: return introHeight
        case .gap: return gapHeight
        case .daySeparator: return daySeparatorHeight
        case .readMarker: return readMarkerHeight
        }
    }

    /// The height of a message row whose body is `body` tall: the top of its content, the body, the blocks under it
    /// and the bottom space; a run's first row is at least as tall as its avatar.
    private static func eventHeight(of item: TimelineItem, body: CGFloat, textWidth: CGFloat) -> CGFloat {
        let blocks = blocksHeight(of: item, textWidth: textWidth)
        let height = contentTop(of: item) + body + blocks + runBottom
        switch item.placement.run {
        case .first: return max(height, runTop + avatarSide + runBottom)
        case .continuation: return height
        }
    }

    /// Whether `item` is an own message that was blocked or failed, which shows the failure line under it wherever it
    /// sits (DESIGN 3.12.1).
    private static func failed(_ item: TimelineItem) -> Bool {
        guard case .outgoing(let echo) = item.content else {
            return false
        }
        return SendingState(echo).isFailure
    }

    /// The height of the blocks under a message's body in a text column of `textWidth`: the replies bar, the reactions
    /// on as many lines as they wrap to, and the reserved status line.
    package static func blocksHeight(of item: TimelineItem, textWidth: CGFloat) -> CGFloat {
        let header = TimelineRowHeader.header(of: item.content)
        var height: CGFloat = 0
        if case .root? = header?.thread {
            height += threadAbove + threadHeight
        }
        if let header, !header.reactions.isEmpty {
            height += reactionsAbove + reactionsHeight(lines: TimelineRowLines.reactionPills(header.reactions, textWidth: textWidth).lines)
        }
        if item.placement.statusLine == .reserved || failed(item) {
            height += statusAbove + statusHeight
        }
        return height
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
    /// A file or an audio clip, drawn as a card.
    case file
    /// A message whose one-line body the row draws: a decryption state, an unsupported event, a location or a poll.
    case notice
    /// A system row.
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
        case .echo: NSUserInterfaceItemIdentifier("timeline.echo")
        case .media: NSUserInterfaceItemIdentifier("timeline.media")
        case .file: NSUserInterfaceItemIdentifier("timeline.file")
        case .notice: NSUserInterfaceItemIdentifier("timeline.notice")
        case .compact: NSUserInterfaceItemIdentifier("timeline.compact")
        case .intro: NSUserInterfaceItemIdentifier("timeline.intro")
        case .gap: NSUserInterfaceItemIdentifier("timeline.gap")
        case .daySeparator: NSUserInterfaceItemIdentifier("timeline.day")
        case .readMarker: NSUserInterfaceItemIdentifier("timeline.readMarker")
        }
    }
}

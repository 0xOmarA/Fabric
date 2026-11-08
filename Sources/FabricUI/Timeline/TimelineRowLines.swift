package import AppKit
internal import Foundation
internal import FabricCore
internal import FabricE2EE
internal import FabricProtocol
package import FabricPresentation
internal import FabricStore
internal import FabricStrings
internal import FabricSync

/// What a transcript row draws besides its message text and media (DESIGN C40, C45, C46, C48): its short texts, its
/// marks, the avatar of a run's first row and where the media sits, framed with `TimelineRowMetrics` so they line up
/// with the row's height.
nonisolated package struct RowDrawing: Equatable {
    /// The short texts.
    package var lines: [RowLine] = []
    /// The marks under them.
    package var marks: [RowMark] = []
    /// The avatar's content and frame on a run's first row.
    package var avatar: RowAvatar?
    /// The conversation intro's avatar.
    package var introAvatar: IntroAvatar?
    /// The controls of an unsent message's failure line (DESIGN 3.12.1).
    package var failure: FailureControls?
    /// The frame of a loading gap's spinner, beside its words (DESIGN 3.8.1).
    package var spinner: NSRect?
}

/// The controls of a failure line (DESIGN 3.12.1): the inline fix, the ellipsis button that opens the fix menu, and the
/// glyph in the avatar column, which opens the same menu.
nonisolated package struct FailureControls: Equatable {
    /// The one fix offered inline, when the row offers one.
    package let fix: InlineFix?
    /// The 18 pt ellipsis button's frame.
    package let more: NSRect
    /// The glyph's frame, centred in the avatar column on the line.
    package let glyph: NSRect
}

/// The fix a failure line offers inline: its action, its words in 13 pt Semibold `accent`, and its frame 8 pt after the
/// line's words.
nonisolated package struct InlineFix: Equatable {
    /// The action.
    package let action: TimelineRowAction
    /// Its words.
    package let title: String
    /// Its frame.
    package let frame: NSRect
}

/// The conversation intro's avatar: what it shows and where.
nonisolated package struct IntroAvatar: Equatable {
    /// The monogram.
    package let content: AvatarContent
    /// The frame in the row.
    package let frame: NSRect
}

/// The avatar of a run's first row: whose it is and where it sits.
nonisolated package struct RowAvatar: Equatable {
    /// The person's user ID, which picks the monogram's hue.
    package let user: String
    /// The name the monogram's initials come from.
    package let name: String
    /// The frame in the row.
    package let frame: NSRect
}

/// The reaction pills of a message laid out in its text column: each pill's line and offset, and how many lines they
/// take, which the row's height reserves (DESIGN C49).
nonisolated package struct ReactionPills: Equatable {
    /// The pills in the message's order.
    package let pills: [ReactionPill]
    /// The lines they take.
    package let lines: Int
}

/// One reaction pill's place: its line, its offset from the text column's leading edge, and its widths.
nonisolated package struct ReactionPill: Equatable {
    /// The reaction.
    package let reaction: ReactionItem
    /// The line, from 0.
    package let line: Int
    /// The offset from the text column's leading edge.
    package let x: CGFloat
    /// The pill's width.
    package let width: CGFloat
    /// The key's width.
    let emojiWidth: CGFloat
    /// The count's width.
    let countWidth: CGFloat
}

/// Whether a row shows the states that hover or keyboard selection reveal: a continuation's time in the gutter.
nonisolated package enum RowReveal: Sendable, Equatable {
    /// At rest.
    case resting
    /// Hovered or selected.
    case revealed
}

/// The short texts and marks of a transcript row and where they sit (DESIGN C40, C45, C46, C48).
nonisolated package enum TimelineRowLines {
    /// The width of the gutter time, right-aligned to the avatar column's trailing edge.
    static let gutterTimeWidth: CGFloat = 48
    /// The name to the name row's time.
    static let nameToTime: CGFloat = 6
    /// Inside a reaction pill, each side.
    static let reactionPadding: CGFloat = 8
    /// Between reaction pills.
    static let reactionGap: CGFloat = 4
    /// Inside the date pill, each side.
    static let datePillPadding: CGFloat = 14

    /// The lines of `item` in a row of `width` and `height` (tests read the texts).
    package static func lines(for item: TimelineItem, width: CGFloat, height: CGFloat, context: TimelineRowContext) -> [RowLine] {
        drawing(for: item, width: width, height: height, context: context, reveal: .resting).lines
    }

    /// Everything `item`'s row draws itself in a row of `width` and `height`.
    package static func drawing(for item: TimelineItem, width: CGFloat, height: CGFloat, context: TimelineRowContext, reveal: RowReveal) -> RowDrawing {
        let textWidth = TimelineRowMetrics.textWidth(inTableOf: width)
        switch TimelineRowMetrics.kind(of: item) {
        case .message, .media, .file, .notice:
            guard let header = TimelineRowHeader.header(of: item.content) else {
                return RowDrawing()
            }
            var drawing = RowDrawing()
            tint(of: item, width: width, height: height, reveal: reveal, into: &drawing)
            nameRow(
                of: item, sender: TimelineText.sender(header.senderLabel).revealForDisplay(), user: header.sender.rawValue, time: header.time,
                textWidth: textWidth, reveal: reveal, into: &drawing)
            shield(of: header, in: drawing, into: &drawing)
            body(of: item, textWidth: textWidth, context: context, into: &drawing)
            footer(of: item, header: header, rowHeight: height, textWidth: textWidth, status: statusText(of: item, header: header, context: context), into: &drawing)
            return drawing
        case .echo:
            guard case .outgoing(let echo) = item.content else {
                return RowDrawing()
            }
            var drawing = RowDrawing()
            let sender = item.placement.ownSender.map { TimelineText.sender($0.label).revealForDisplay() } ?? L10n.timelineYou()
            nameRow(
                of: item, sender: sender, user: item.placement.ownSender?.user.rawValue ?? sender, time: echo.stamp?.time ?? "", textWidth: textWidth,
                reveal: reveal, into: &drawing)
            let state = SendingState(echo)
            if let media = echo.media {
                echoMedia(media, of: item, name: echo.body?.revealForDisplay() ?? "", phase: echo.phase, rowHeight: height, textWidth: textWidth, into: &drawing)
            }
            switch state {
            case .quiet:
                break
            case .failure(let words):
                failureLine(words, fixes: SendingFixes.of(item), rowHeight: height, textWidth: textWidth, into: &drawing)
            case .status(let words, let progress):
                if item.placement.statusLine == .reserved {
                    statusLine(words, progress: echo.media == nil ? progress : nil, rowHeight: height, textWidth: textWidth, into: &drawing)
                }
            }
            return drawing
        case .compact:
            return systemRow(of: item, textWidth: textWidth, height: height, context: context)
        case .intro:
            return introRow(textWidth: textWidth, context: context)
        case .gap:
            return gapRow(of: item, width: width, height: height, context: context)
        case .daySeparator:
            return dayDivider(of: item, width: width, context: context)
        case .readMarker:
            return newLine(width: width, height: height)
        }
    }

    // MARK: Message rows

    /// The row tint of a message the account's push rules highlighted, on anyone else's message: the mention tint across
    /// the row and its 3 pt bar at the leading edge (DESIGN C40, C41). The tint is opaque in light mode and covers the
    /// row view's own hover fill, so a hovered or selected highlighted row draws `rowHover` over the tint here (3.8.1).
    private static func tint(of item: TimelineItem, width: CGFloat, height: CGFloat, reveal: RowReveal, into drawing: inout RowDrawing) {
        guard case .message(let message) = item.content, message.header.authorship == .others, message.mentionsOfYou.highlight == .highlighted else {
            return
        }
        let row = NSRect(x: 0, y: 0, width: width, height: height)
        drawing.marks.append(RowMark(frame: row, shape: .rounded(radius: 0, fill: .mentionRowTint, edge: nil)))
        if reveal == .revealed {
            drawing.marks.append(RowMark(frame: row, shape: .rounded(radius: 0, fill: .rowHover, edge: nil)))
        }
        drawing.marks.append(RowMark(frame: NSRect(x: 0, y: 0, width: 3, height: height), shape: .rounded(radius: 0, fill: .mentionBar, edge: nil)))
    }

    /// The authenticity shield in the name row's badge slot, 6 pt after the time (DESIGN 3.8.3): `exclamationmark.shield`
    /// in `metaText`, in `failure` for a message another user's device encrypted. Trusted messages draw nothing.
    private static func shield(of header: EventHeader, in current: RowDrawing, into drawing: inout RowDrawing) {
        guard let time = current.lines.last(where: { $0.style == .secondary || $0.style == .sender }) else {
            return
        }
        let colour: ColourRole
        switch header.authenticity {
        case .notEncrypted, .decrypted(.verified), .decrypted(.crossSignedUnverifiedUser), .decrypted(.sharedByInviter): return
        case .decrypted(.otherUsersDevice): colour = .failure
        case .decrypted(.identitylessDevice), .decrypted(.notCrossSigned), .decrypted(.unauthenticatedSource), .decrypted(.deletedDevice),
            .decrypted(.senderIdentityChanged):
            colour = .metaText
        }
        let x = time.style == .secondary ? time.frame.minX + measure(time.text, font: time.style.font) + 6 : time.frame.maxX + 6
        drawing.marks.append(
            RowMark(
                frame: NSRect(x: x, y: TimelineRowMetrics.runTop + 2, width: 16, height: 16),
                shape: .symbol(.exclamationmarkShield, size: 12, weight: .regular, colour: colour)))
    }

    /// The name row of a run's first row (avatar, name, time) or a continuation's gutter time.
    private static func nameRow(
        of item: TimelineItem, sender: String, user: String, time: String, textWidth: CGFloat, reveal: RowReveal, into drawing: inout RowDrawing
    ) {
        let leading = TimelineRowMetrics.textLeading
        switch item.placement.run {
        case .first:
            let top = TimelineRowMetrics.runTop
            let height = TimelineRowMetrics.headerHeight
            drawing.avatar = RowAvatar(
                user: user, name: sender,
                frame: NSRect(x: TimelineRowMetrics.leadingInset, y: top, width: TimelineRowMetrics.avatarSide, height: TimelineRowMetrics.avatarSide))
            let nameFont = RowLineStyle.sender.font
            let timeFont = RowLineStyle.secondary.font
            let timeWidth = time.isEmpty ? 0 : ceil(measure(time, font: timeFont)) + 2
            let nameWidth = min(ceil(measure(sender, font: nameFont)) + 1, max(textWidth - timeWidth - nameToTime, 0))
            drawing.lines.append(RowLine(text: sender, frame: NSRect(x: leading, y: top, width: nameWidth, height: height), style: .sender))
            if !time.isEmpty {
                let timeTop = top + nameFont.ascender - timeFont.ascender
                drawing.lines.append(
                    RowLine(text: time, frame: NSRect(x: leading + nameWidth + nameToTime, y: timeTop, width: timeWidth, height: height), style: .secondary))
            }
        case .continuation:
            guard reveal == .revealed, let header = TimelineRowHeader.header(of: item.content) else {
                return
            }
            let font = RowLineStyle.gutterTime.font
            let top = TimelineRowMetrics.continuationTop + bodyFont.ascender - font.ascender
            let trailing = TimelineRowMetrics.leadingInset + TimelineRowMetrics.avatarSide
            drawing.lines.append(
                RowLine(
                    text: header.time, frame: NSRect(x: trailing - gutterTimeWidth, y: top, width: gutterTimeWidth, height: 16), style: .gutterTime,
                    alignment: .trailing))
        }
    }

    /// The body a notice or media row draws itself: a decryption state's shield and words, a location or poll's line,
    /// or media's file name line.
    private static func body(of item: TimelineItem, textWidth: CGFloat, context: TimelineRowContext, into drawing: inout RowDrawing) {
        let leading = TimelineRowMetrics.textLeading
        let top = TimelineRowMetrics.contentTop(of: item)
        let height = TimelineRowMetrics.noticeHeight
        switch item.content {
        case .undecryptable, .unsupported:
            let symbol: SymbolName = if case .undecryptable = item.content { .xmarkShield } else { .exclamationmarkCircle }
            drawing.marks.append(RowMark(frame: NSRect(x: leading, y: top + 2, width: 16, height: 16), shape: .symbol(symbol, size: 13, weight: .regular, colour: .metaText)))
            drawing.lines.append(
                RowLine(
                    text: TimelineText.summary(of: item.content, context: context), frame: NSRect(x: leading + 20, y: top, width: max(textWidth - 20, 0), height: height),
                    style: .placeholder))
        case .awaitingDecryption:
            drawing.lines.append(
                RowLine(text: L10n.timelineAwaitingDecryption() + "…", frame: NSRect(x: leading, y: top, width: textWidth, height: height), style: .placeholder))
        case .location, .poll:
            drawing.lines.append(
                RowLine(text: TimelineText.summary(of: item.content, context: context), frame: NSRect(x: leading, y: top, width: textWidth, height: height), style: .notice))
        case .media(let media) where media.kind == .file || media.kind == .audio:
            fileCard(of: media, top: top + TimelineRowMetrics.mediaAbove, textWidth: textWidth, into: &drawing)
        case .media(let media) where media.kind == .sticker:
            break
        case .media(let media):
            let name = media.media.filename ?? media.body.revealForDisplay()
            let font = RowLineStyle.fileName.font
            let nameWidth = min(ceil(measure(name, font: font)) + 1, max(textWidth - 16, 0))
            let lineTop = top + TimelineRowMetrics.fileNameAbove
            drawing.lines.append(
                RowLine(text: name, frame: NSRect(x: leading, y: lineTop, width: nameWidth, height: TimelineRowMetrics.fileNameHeight), style: .fileName))
            drawing.marks.append(
                RowMark(
                    frame: NSRect(x: leading + nameWidth + 3, y: lineTop + 1, width: 12, height: 14),
                    shape: .symbol(.chevronDown, size: 9, weight: .semibold, colour: .metaText)))
        default:
            break
        }
    }

    /// A file or audio clip's card (DESIGN C42, `rich-content/050`): a 360 x 60 pt card with a hairline edge, a 40 pt
    /// tile holding the kind's symbol, the file's name in bold and its kind under it.
    private static func fileCard(of media: MediaItem, top: CGFloat, textWidth: CGFloat, into drawing: inout RowDrawing) {
        let leading = TimelineRowMetrics.textLeading
        let card = NSRect(x: leading, y: top, width: min(TimelineRowMetrics.fileCardWidth, textWidth), height: TimelineRowMetrics.fileCardHeight)
        drawing.marks.append(RowMark(frame: card, shape: .rounded(radius: 8, fill: .cardBackground, edge: .hairline)))
        let tile = NSRect(x: card.minX + 10, y: card.minY + 10, width: 40, height: 40)
        drawing.marks.append(RowMark(frame: tile, shape: .rounded(radius: 8, fill: .accent, edge: nil)))
        let symbol: SymbolName = media.kind == .audio ? .playFill : .docFill
        drawing.marks.append(RowMark(frame: tile, shape: .symbol(symbol, size: 17, weight: .regular, colour: .onPrimary)))
        let name = media.media.filename ?? media.body.revealForDisplay()
        let textX = tile.maxX + 12
        let textWidth = max(card.maxX - 12 - textX, 0)
        drawing.lines.append(RowLine(text: name, frame: NSRect(x: textX, y: card.minY + 11, width: textWidth, height: 19), style: .fileTitle))
        let fileExtension = (name as NSString).pathExtension.uppercased()
        let detail = media.kind == .audio ? L10n.previewAudio() : (fileExtension.isEmpty ? L10n.timelineFileKind() : fileExtension)
        drawing.lines.append(RowLine(text: detail, frame: NSRect(x: textX, y: card.minY + 31, width: textWidth, height: 17), style: .fileName))
    }

    /// The frame of a media row's box: under the file name line, in the text column.
    package static func mediaFrame(of item: TimelineItem, box: CGSize) -> NSRect {
        let top = TimelineRowMetrics.contentTop(of: item) + TimelineRowMetrics.fileNameLine(of: item) + TimelineRowMetrics.mediaAbove
        return NSRect(x: TimelineRowMetrics.textLeading, y: top, width: box.width, height: box.height)
    }

    /// The replies bar, the reaction pills and the status line under a message, placed from the row's bottom.
    private static func footer(
        of item: TimelineItem, header: EventHeader, rowHeight: CGFloat, textWidth: CGFloat, status: String?, into drawing: inout RowDrawing
    ) {
        let leading = TimelineRowMetrics.textLeading
        var cursor = rowHeight - TimelineRowMetrics.runBottom
        if let status {
            cursor -= TimelineRowMetrics.statusHeight
            drawing.lines.append(
                RowLine(text: status, frame: NSRect(x: leading, y: cursor, width: textWidth, height: TimelineRowMetrics.statusHeight), style: .status))
            cursor -= TimelineRowMetrics.statusAbove
        }
        if !header.reactions.isEmpty {
            let pills = reactionPills(header.reactions, textWidth: textWidth)
            cursor -= TimelineRowMetrics.reactionsHeight(lines: pills.lines)
            reactions(pills, top: cursor, into: &drawing)
            cursor -= TimelineRowMetrics.reactionsAbove
        }
        if case .root(let replies, _) = header.thread {
            cursor -= TimelineRowMetrics.threadHeight
            let count: Int64 =
                switch replies {
                case .exact(let value), .approximate(atLeast: let value): value
                }
            let text = L10n.a11yThreadReplies(count: Int(clamping: count))
            let font = RowLineStyle.link.font
            let top = cursor + (TimelineRowMetrics.threadHeight - ceil(font.ascender - font.descender)) / 2
            drawing.lines.append(RowLine(text: text, frame: NSRect(x: leading, y: top, width: textWidth, height: 18), style: .link))
        }
    }

    /// Where each reaction pill of `reactions` sits in a text column of `textWidth` (rounded to the whole point the
    /// row's measured width is, so the row's height and its drawing agree): left to right, a pill that does not fit
    /// starting the next line, as Slack wraps them, so none is dropped.
    package static func reactionPills(_ reactions: [ReactionItem], textWidth: CGFloat) -> ReactionPills {
        let limit = textWidth.rounded()
        let emojiFont = FabricFont.font(.reactionEmoji)
        let countFont = RowLineStyle.reaction.font
        var pills: [ReactionPill] = []
        var x: CGFloat = 0
        var line = 0
        for reaction in reactions {
            let count = String(reaction.count)
            let emojiWidth = ceil(measure(reaction.key, font: emojiFont))
            let countWidth = ceil(measure(count, font: countFont))
            let width = reactionPadding + emojiWidth + 4 + countWidth + reactionPadding
            if x > 0, x + width > limit {
                line += 1
                x = 0
            }
            pills.append(ReactionPill(reaction: reaction, line: line, x: x, width: width, emojiWidth: emojiWidth, countWidth: countWidth))
            x += width + reactionGap
        }
        return ReactionPills(pills: pills, lines: reactions.isEmpty ? 0 : line + 1)
    }

    /// The reaction pills from `top`: each key and count in a capsule, the account's own in its own fill and edge.
    private static func reactions(_ layout: ReactionPills, top: CGFloat, into drawing: inout RowDrawing) {
        let height = TimelineRowMetrics.reactionsHeight
        let countFont = RowLineStyle.reaction.font
        for placed in layout.pills {
            let reaction = placed.reaction
            let x = TimelineRowMetrics.textLeading + placed.x
            let lineTop = top + CGFloat(placed.line) * (height + reactionGap)
            let own: Bool = if case .none = reaction.own { false } else { true }
            let pill = NSRect(x: x, y: lineTop, width: placed.width, height: height)
            drawing.marks.append(
                RowMark(
                    frame: pill,
                    shape: .rounded(radius: height / 2, fill: own ? .ownReactionFill : .reactionFill, edge: own ? .ownReactionEdge : .reactionEdge)))
            drawing.lines.append(
                RowLine(
                    text: reaction.key, frame: NSRect(x: x + reactionPadding, y: lineTop + (height - 18) / 2, width: placed.emojiWidth + 1, height: 18),
                    style: .notice))
            let countTop = lineTop + (height - ceil(countFont.ascender - countFont.descender)) / 2
            drawing.lines.append(
                RowLine(
                    text: String(reaction.count), frame: NSRect(x: x + reactionPadding + placed.emojiWidth + 4, y: countTop, width: placed.countWidth + 1, height: 16),
                    style: own ? .ownReaction : .reaction))
        }
    }

    /// The status line of an echo row, placed from the row's bottom: its words and, while it uploads, a 3 pt bar in
    /// `accent` on a `tileFill` track after them (DESIGN C48, 3.12.1).
    private static func statusLine(_ text: String, progress: Double?, rowHeight: CGFloat, textWidth: CGFloat, into drawing: inout RowDrawing) {
        let top = rowHeight - TimelineRowMetrics.runBottom - TimelineRowMetrics.statusHeight
        let leading = TimelineRowMetrics.textLeading
        drawing.lines.append(RowLine(text: text, frame: NSRect(x: leading, y: top, width: textWidth, height: TimelineRowMetrics.statusHeight), style: .status))
        guard let progress else {
            return
        }
        let start = leading + ceil(measure(text, font: RowLineStyle.status.font)) + 8
        let track = NSRect(x: start, y: top + (TimelineRowMetrics.statusHeight - 3) / 2, width: min(160, max(textWidth - (start - leading), 0)), height: 3)
        drawing.marks.append(RowMark(frame: track, shape: .rounded(radius: 1.5, fill: .tileFill, edge: nil)))
        drawing.marks.append(
            RowMark(frame: NSRect(x: track.minX, y: track.minY, width: track.width * min(max(progress, 0), 1), height: 3), shape: .rounded(radius: 1.5, fill: .accent, edge: nil)))
    }

    /// The media an echo reserves (DESIGN C42, 3.12.1): a picture's frame of its declared size under its file name, or a
    /// file's card naming the file as the placed row's will, placed from the row's bottom so the row keeps its height
    /// when the placed event replaces it; while it uploads, a 3 pt `accent` bar runs along the frame's bottom edge,
    /// inside its corners, as wide as the share sent.
    private static func echoMedia(
        _ media: EchoMedia, of item: TimelineItem, name: String, phase: OutgoingPhase, rowHeight: CGFloat, textWidth: CGFloat,
        into drawing: inout RowDrawing
    ) {
        let bottom = rowHeight - TimelineRowMetrics.runBottom - TimelineRowMetrics.blocksHeight(of: item, textWidth: textWidth)
        let size = TimelineRowMetrics.echoMediaSize(of: media, textWidth: textWidth)
        let frame = NSRect(x: TimelineRowMetrics.textLeading, y: bottom - size.height, width: size.width, height: size.height)
        let radius: CGFloat = 8
        switch media {
        case .visual:
            drawing.marks.append(RowMark(frame: frame, shape: .rounded(radius: radius, fill: .tileFill, edge: nil)))
        case .file:
            drawing.marks.append(RowMark(frame: frame, shape: .rounded(radius: radius, fill: .cardBackground, edge: .hairline)))
            let tile = NSRect(x: frame.minX + 10, y: frame.minY + 10, width: 40, height: 40)
            drawing.marks.append(RowMark(frame: tile, shape: .rounded(radius: 8, fill: .accent, edge: nil)))
            drawing.marks.append(RowMark(frame: tile, shape: .symbol(.docFill, size: 17, weight: .regular, colour: .onPrimary)))
            let textX = tile.maxX + 12
            let nameWidth = max(frame.maxX - 12 - textX, 0)
            drawing.lines.append(RowLine(text: name, frame: NSRect(x: textX, y: frame.minY + 11, width: nameWidth, height: 19), style: .fileTitle))
            let fileExtension = (name as NSString).pathExtension.uppercased()
            drawing.lines.append(
                RowLine(
                    text: fileExtension.isEmpty ? L10n.timelineFileKind() : fileExtension, frame: NSRect(x: textX, y: frame.minY + 31, width: nameWidth, height: 17),
                    style: .fileName))
        }
        guard case .uploading(let done, let total) = phase else {
            return
        }
        let share = total > 0 ? min(max(Double(done) / Double(total), 0), 1) : 0
        let track = NSRect(x: frame.minX + radius, y: frame.maxY - 3, width: max(frame.width - 2 * radius, 0), height: 3)
        drawing.marks.append(RowMark(frame: track, shape: .rounded(radius: 1.5, fill: .tileFill, edge: nil)))
        drawing.marks.append(
            RowMark(frame: NSRect(x: track.minX, y: track.minY, width: track.width * share, height: 3), shape: .rounded(radius: 1.5, fill: .accent, edge: nil)))
    }

    /// The failure line under a message that was not sent (DESIGN 3.12.1), in the line's slot at the row's bottom: the
    /// red glyph centred in the avatar column, the words in `failure`, then 8 pt after them the inline fix in `accent`
    /// where the row offers one, and the ellipsis button that opens the fix menu.
    private static func failureLine(_ text: String, fixes: SendingFixes?, rowHeight: CGFloat, textWidth: CGFloat, into drawing: inout RowDrawing) {
        let height = TimelineRowMetrics.statusHeight
        let top = rowHeight - TimelineRowMetrics.runBottom - height
        let leading = TimelineRowMetrics.textLeading
        let glyph = NSRect(x: TimelineRowMetrics.leadingInset, y: top + (height - 18) / 2, width: TimelineRowMetrics.avatarSide, height: 18)
        drawing.marks.append(RowMark(frame: glyph, shape: .symbol(.exclamationmarkCircleFill, size: 16, weight: .regular, colour: .destructive)))
        let font = RowLineStyle.failure.font
        let wordsWidth = min(ceil(measure(text, font: font)) + 1, textWidth)
        drawing.lines.append(RowLine(text: text, frame: NSRect(x: leading, y: top - 1, width: wordsWidth, height: height + 2), style: .failure))
        var trailing = leading + wordsWidth
        var fix: InlineFix?
        if let action = fixes?.inline {
            let title = action.title
            let frame = NSRect(x: trailing + 8, y: top - 2.5, width: ceil(measure(title, font: font)) + 2, height: height + 2)
            fix = InlineFix(action: action, title: title, frame: frame)
            trailing = frame.maxX
        }
        let more = NSRect(x: trailing + 8, y: top + (height - 18) / 2, width: 18, height: 18)
        drawing.failure = FailureControls(fix: fix, more: more, glyph: glyph)
    }

    /// The status line of a placed message (DESIGN C48, 3.10): on the newest own message, "Delivered" until someone
    /// else's receipt reaches it, then "Read 9:41 AM" in a one-to-one conversation or the readers in a group; nothing
    /// elsewhere.
    package static func statusText(of item: TimelineItem, header: EventHeader, context: TimelineRowContext) -> String? {
        guard item.placement.statusLine == .reserved else {
            return nil
        }
        guard case .readers(let shown) = context.readers, shown.event == header.event, !shown.readers.isEmpty else {
            return L10n.timelineDelivered()
        }
        switch shown.oneToOneReadTime {
        case .readAt(let instant):
            return L10n.timelineReadAt(time: TimeFormatter(calendar: .autoupdatingCurrent, locale: context.locale).time(of: instant))
        case .readWithoutTime:
            return L10n.timelineReadByOne(reader: readerName(shown.readers[0]))
        case .notShown:
            break
        }
        let names = shown.readers.map(readerName)
        switch names.count {
        case 1: return L10n.timelineReadByOne(reader: names[0])
        case 2: return L10n.timelineReadByTwo(first: names[0], second: names[1])
        case 3: return L10n.timelineReadByThree(first: names[0], second: names[1], third: names[2])
        default: return L10n.timelineReadByMany(first: names[0], second: names[1], others: names.count - 2)
        }
    }

    /// A reader as the status line names them: the short form of their name when it reads as a person's name, else the
    /// name or the user ID (DESIGN C48).
    private static func readerName(_ reader: NamedReader) -> UserText {
        guard case .named(let name) = reader.name else {
            return UserText(reader.reader.user.rawValue)
        }
        let full = name.revealForDisplay()
        let formatter = PersonNameComponentsFormatter()
        formatter.style = .short
        guard let components = formatter.personNameComponents(from: full), components.givenName != nil else {
            return name
        }
        let short = formatter.string(from: components)
        return short.isEmpty ? name : UserText(short)
    }



    // MARK: Other rows

    /// A system row: its symbol centred in the avatar column, the sentence in the text column, the time after it.
    private static func systemRow(of item: TimelineItem, textWidth: CGFloat, height: CGFloat, context: TimelineRowContext) -> RowDrawing {
        var drawing = RowDrawing()
        let leading = TimelineRowMetrics.textLeading
        let column = NSRect(x: TimelineRowMetrics.leadingInset, y: 0, width: TimelineRowMetrics.avatarSide, height: height)
        if case .redacted = item.content {
            let tile = NSRect(x: column.minX, y: (height - 24) / 2, width: column.width, height: 24)
            drawing.marks.append(RowMark(frame: tile.insetBy(dx: 6, dy: 0), shape: .rounded(radius: 6, fill: .tileFill, edge: nil)))
            drawing.marks.append(RowMark(frame: tile, shape: .symbol(.trash, size: 12, weight: .regular, colour: .metaText)))
        } else if let symbol = systemSymbol(of: item.content) {
            drawing.marks.append(RowMark(frame: column, shape: .symbol(symbol, size: 14, weight: .regular, colour: .metaText)))
        }
        let summary = TimelineText.summary(of: item.content, context: context)
        let time = TimelineRowHeader.header(of: item.content)?.time ?? ""
        let font = RowLineStyle.summary.font
        let timeFont = RowLineStyle.secondary.font
        let timeWidth = time.isEmpty ? 0 : ceil(measure(time, font: timeFont)) + 2
        let summaryWidth = min(ceil(measure(summary, font: font)) + 1, max(textWidth - timeWidth - nameToTime, 0))
        let top = (height - 18) / 2
        drawing.lines.append(RowLine(text: summary, frame: NSRect(x: leading, y: top, width: summaryWidth, height: 18), style: .summary))
        if !time.isEmpty {
            let timeTop = top + font.ascender - timeFont.ascender
            drawing.lines.append(
                RowLine(text: time, frame: NSRect(x: leading + summaryWidth + nameToTime, y: timeTop, width: timeWidth, height: 18), style: .secondary))
        }
        return drawing
    }

    /// The symbol a system row draws in its avatar column (DESIGN C46).
    private static func systemSymbol(of content: TimelineItemContent) -> SymbolName? {
        switch content {
        case .stateChange(let change):
            switch change.change {
            case .membership(let membership):
                switch membership.kind {
                case .joined, .invited, .knockAccepted, .unbanned, .thirdPartyInviteBound: .personBadgePlus
                case .left, .declinedInvite, .inviteWithdrawn, .kicked, .banned, .kickedAndBanned, .knockDeclined, .knockWithdrawn: .personBadgeMinus
                case .knocked, .knockedAgain: .handRaised
                case .profileChanged: .pencil
                case .other: .person2
                }
            case .roomName, .topic, .avatar: .pencil
            case .encryptionEnabled: .checkmarkShield
            case .created: .plus
            case .joinRules, .historyVisibility, .canonicalAlias: .globe
            case .powerLevels: .keyFill
            case .pinnedEvents: .pin
            case .tombstone: .arrowUpForwardApp
            case .policyRule, .policyServer: .handRaised
            case .serverACL: .serverRack
            case .thirdPartyInvite, .thirdPartyInviteRevoked: .envelope
            }
        case .collapsedRun: .person2
        case .call: .phone
        case .verificationRequest: .personBadgeShieldCheckmark
        case .boundary: nil
        default: nil
        }
    }

    /// The conversation intro at the top of history (DESIGN 3.8.1, `messages/052`): a 64 pt avatar with the title
    /// beside it, the sentence that says where the conversation starts, and the one line about encryption, absent
    /// while the encryption is unknown.
    private static func introRow(textWidth: CGFloat, context: TimelineRowContext) -> RowDrawing {
        var drawing = RowDrawing()
        guard case .known(let intro) = context.intro else {
            return drawing
        }
        let leading = TimelineRowMetrics.leadingInset
        let side = TimelineRowMetrics.introAvatarSide
        let top: CGFloat = 24
        let title = introTitle(intro.title, locale: context.locale)
        drawing.introAvatar = IntroAvatar(
            content: intro.direct
                ? .personMonogram(userID: intro.person?.rawValue ?? intro.room.rawValue, name: title) : .roomMonogram(roomID: intro.room.rawValue, name: title),
            frame: NSRect(x: leading, y: top, width: side, height: side))
        let width = TimelineRowMetrics.textLeading - leading + textWidth
        drawing.lines.append(
            RowLine(text: title, frame: NSRect(x: leading + side + 14, y: top + (side - 30) / 2, width: max(width - side - 14, 0), height: 30), style: .introTitle))
        let sentence = intro.direct ? L10n.timelineIntroDirect(person: UserText(title)) : L10n.timelineIntroRoom(room: UserText(title))
        let sentenceTop = top + side + 14
        drawing.lines.append(RowLine(text: sentence, frame: NSRect(x: leading, y: sentenceTop, width: width, height: 20), style: .notice))
        let lineTop = sentenceTop + 26
        switch intro.encryption {
        case .encrypted, .notEncrypted:
            let encrypted = intro.encryption == .encrypted
            drawing.marks.append(
                RowMark(
                    frame: NSRect(x: leading, y: lineTop, width: 16, height: 18),
                    shape: .symbol(encrypted ? .checkmarkShield : .shieldSlash, size: 13, weight: .regular, colour: .metaText)))
            drawing.lines.append(
                RowLine(
                    text: encrypted ? L10n.timelineIntroEncrypted() : L10n.timelineIntroNotEncrypted(),
                    frame: NSRect(x: leading + 21, y: lineTop, width: max(width - 21, 0), height: 18), style: .summary))
        case .unknown:
            break
        }
        return drawing
    }

    /// The intro's title: the room's name, or the names the list joins for it.
    private static func introTitle(_ title: RoomTitle, locale: Locale) -> String {
        switch title {
        case .plain(let text): text.revealForDisplay()
        case .sentence(.heroesAndOthers(let names, _)), .sentence(.emptyRoom(formerMembers: let names)):
            names.map { $0.revealForDisplay() }.formatted(.list(type: .and).locale(locale))
        case .sentence(.invitation(from: let inviter)): inviter.revealForDisplay()
        }
    }

    /// A gap row: a centred pill holding its words, a link while it offers to load.
    private static func gapRow(of item: TimelineItem, width: CGFloat, height: CGFloat, context: TimelineRowContext) -> RowDrawing {
        guard case .gap(let gap) = item.content else {
            return RowDrawing()
        }
        var drawing = RowDrawing()
        let text = TimelineText.gapSummary(gap, activity: context.activity(of: gap.gap), freshness: context.freshness)
        let loading = gapIsLoading(gap, context: context)
        let pill = gapPill(for: text, width: width, height: height, spinner: loading)
        drawing.marks.append(RowMark(frame: pill, shape: .rounded(radius: pill.height / 2, fill: .tileFill, edge: nil)))
        if !gapOffersLoading(gap, context: context) {
            let inset: CGFloat = loading ? 12 + gapSpinnerSide + 6 : 12
            drawing.lines.append(
                RowLine(text: text, frame: NSRect(x: pill.minX + inset, y: pill.minY + (24 - 18) / 2 + 1, width: pill.width - inset - 12, height: 18), style: .summary))
        }
        if loading {
            drawing.spinner = NSRect(x: pill.minX + 12, y: pill.minY + (pill.height - gapSpinnerSide) / 2, width: gapSpinnerSide, height: gapSpinnerSide)
        }
        return drawing
    }

    /// The gap row's centred 24 pt pill around `text` in a row of `width` and `height`; while the gap offers loading,
    /// the row's button sits on it and shows the words.
    package static func gapPill(for text: String, width: CGFloat, height: CGFloat, spinner: Bool = false) -> NSRect {
        let textWidth = ceil(measure(text, font: RowLineStyle.summary.font)) + 1 + (spinner ? gapSpinnerSide + 6 : 0)
        return NSRect(x: ((width - textWidth) / 2 - 12).rounded(), y: ((height - 24) / 2).rounded(), width: textWidth + 24, height: 24)
    }

    /// The side of a loading gap's spinner (DESIGN 3.8.1: 12 pt).
    package static let gapSpinnerSide: CGFloat = 12

    /// Whether the gap's own history request is loading, which shows the spinner and "Loading…".
    package static func gapIsLoading(_ gap: GapItem, context: TimelineRowContext) -> Bool {
        if case .loading(let loading) = context.activity(of: gap.gap), loading == gap.gap { true } else { false }
    }

    /// Whether the gap offers to load its history: neither loading, nor offline, nor unavailable.
    package static func gapOffersLoading(_ gap: GapItem, context: TimelineRowContext) -> Bool {
        switch (context.activity(of: gap.gap), context.freshness, gap.fill) {
        case (.loading(let loading), _, _) where loading == gap.gap: false
        case (_, .offline, _), (_, _, .unavailable): false
        default: true
        }
    }

    /// A day divider: a hairline across the card at the band's centre and, on it, the day's pill with its chevron.
    private static func dayDivider(of item: TimelineItem, width: CGFloat, context: TimelineRowContext) -> RowDrawing {
        guard case .daySeparator(let separator) = item.content else {
            return RowDrawing()
        }
        var drawing = RowDrawing()
        let height = TimelineRowMetrics.daySeparatorHeight
        let centre = (height / 2).rounded(.down)
        drawing.marks.append(RowMark(frame: NSRect(x: 0, y: centre, width: width, height: 1), shape: .rounded(radius: 0, fill: .hairline, edge: nil)))
        let label = DayDividerLabel.text(of: separator, today: context.today, locale: context.locale)
        let font = RowLineStyle.separator.font
        let labelWidth = ceil(measure(label, font: font)) + 1
        let chevron: CGFloat = 10
        let pillWidth = datePillPadding + labelWidth + 5 + chevron + datePillPadding - 2
        let pillHeight = TimelineRowMetrics.datePillHeight
        let pill = NSRect(x: ((width - pillWidth) / 2).rounded(), y: centre - pillHeight / 2 + 0.5, width: pillWidth, height: pillHeight)
        drawing.marks.append(RowMark(frame: pill, shape: .rounded(radius: pillHeight / 2, fill: .cardBackground, edge: .hairline)))
        let labelHeight = ceil(font.ascender - font.descender)
        drawing.lines.append(
            RowLine(
                text: label, frame: NSRect(x: pill.minX + datePillPadding, y: pill.minY + (pillHeight - labelHeight) / 2, width: labelWidth, height: labelHeight + 2),
                style: .separator))
        drawing.marks.append(
            RowMark(
                frame: NSRect(x: pill.minX + datePillPadding + labelWidth + 5, y: pill.minY, width: chevron, height: pillHeight),
                shape: .symbol(.chevronDown, size: 8, weight: .bold, colour: .nameText)))
        return drawing
    }

    /// The New line: a rule across the card in the New line's colour with "New" at its trailing end.
    private static func newLine(width: CGFloat, height: CGFloat) -> RowDrawing {
        var drawing = RowDrawing()
        let label = L10n.timelineNewLine()
        let font = RowLineStyle.marker.font
        let labelWidth = ceil(measure(label, font: font)) + 1
        let labelX = width - TimelineRowMetrics.trailingInset - labelWidth
        let centre = (height / 2).rounded(.down)
        drawing.marks.append(RowMark(frame: NSRect(x: 0, y: centre, width: max(labelX - 6, 0), height: 1), shape: .rounded(radius: 0, fill: .newLine, edge: nil)))
        let labelHeight = ceil(font.ascender - font.descender)
        drawing.lines.append(
            RowLine(text: label, frame: NSRect(x: labelX, y: centre - labelHeight / 2, width: labelWidth, height: labelHeight + 2), style: .marker))
        return drawing
    }

    // MARK: Measuring

    /// The font of the body text the row's own lines line up with.
    private static var bodyFont: NSFont {
        FabricFont.font(.messageBody, scale: .size13)
    }

    /// The width `text` takes in `font` on one line.
    static func measure(_ text: String, font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }
}

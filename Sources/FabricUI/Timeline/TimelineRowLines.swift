package import AppKit
internal import Foundation
package import FabricCore
internal import FabricE2EE
internal import FabricMedia
internal import FabricProtocol
package import FabricPresentation
internal import FabricStore
internal import FabricStrings
internal import FabricSync

/// What a transcript row draws besides its message text and media (DESIGN C40, C45, C46, 3.12): its short texts, its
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
    /// The controls of a failed message's line (DESIGN 3.12.1).
    package var failure: FailureControls?
    /// The one link a notice row offers after its words: Show Message on a collapsed message from a device its sender
    /// has not cross-signed (`UnverifiedDeviceHold`), Encryption Settings… on a message this Mac cannot decrypt where
    /// Settings holds the remedy (`UndecryptableText`).
    package var inlineAction: InlineFix?
    /// The frame of a loading gap's spinner, beside its words (DESIGN 3.8.1).
    package var spinner: NSRect?
    /// The direct conversation intro's View Profile button.
    package var profileButton: IntroProfileButton?
    /// The line that draws the name row's time or a continuation's gutter time (laid out
    /// whether or not the gutter time shows), which carries the full date and time as its tooltip (C40).
    package var time: RowLine?
    /// The part a click opens the message's file from, in the row: a file's card, or a picture's or video's name (C42).
    package var opens: NSRect?
    /// The "Not encrypted" mark of a message that arrived in clear in an encrypted conversation, with its tooltip.
    package var notEncrypted: NotEncryptedMark?
    /// A poll's answers, each a control over its row (DESIGN C44).
    package var pollOptions: [PollOptionControl] = []
    /// The frame of a poll's End Poll… control, while the card offers it.
    package var pollEnd: NSRect?
    /// The faces of a poll's voters, before each answer's count (DESIGN C44).
    package var pollFaces: [PollFace] = []
}

/// The "Not encrypted" mark in the name row's badge slot (`AuthenticityMark.sentInClear`): its frame, which a tooltip
/// view covers, and the sentence the tooltip and VoiceOver say.
nonisolated package struct NotEncryptedMark: Equatable {
    /// The frame of the glyph and its words in the row.
    package let frame: NSRect
    /// The tooltip's sentence.
    package let help: String
}

/// The direct conversation intro's View Profile button (Slack's, `owner/02`): whose profile it opens and its frame; the
/// row draws its outline and title, and a transparent button over them takes the click and VoiceOver.
nonisolated package struct IntroProfileButton: Equatable {
    /// The person whose profile it opens.
    package let person: UserId
    /// The frame in the row.
    package let frame: NSRect
}

/// The controls of a failed message's line, Slack's failed-message look (owner 2026-11-08): the one fix offered inline
/// (Try Again where the row offers it), then Delete, as Slack offers retry and delete under a message that did not send,
/// and the red glyph in the avatar column, a button that opens the fix menu with every fix and the full reason.
nonisolated package struct FailureControls: Equatable {
    /// The one fix offered inline, when the row offers one.
    package let fix: InlineFix?
    /// Delete, which removes the message that never left this Mac; absent only where the row cannot delete it.
    package let delete: InlineFix?
    /// The glyph's frame, centred in the avatar column on the line.
    package let glyph: NSRect
}

/// An action a failed message's line offers inline: its action, its words in 13 pt Semibold `accent`, and its frame
/// after the line's words.
nonisolated package struct InlineFix: Equatable {
    /// The action.
    package let action: TimelineRowAction
    /// Its words.
    package let title: String
    /// Its frame.
    package let frame: NSRect
    /// The row-relative baseline to align the history keys button's title to.
    package var baseline: CGFloat? = nil
}

/// The conversation intro's avatar: what it shows and where.
nonisolated package struct IntroAvatar: Equatable {
    /// The monogram or default avatar, shown while no photo is decoded.
    package let content: AvatarContent
    /// The person's picture, which replaces `content` once decoded (C28).
    package var photo: MxcUri? = nil
    /// The frame in the row.
    package let frame: NSRect
}

/// The avatar of a run's first row: whose it is and where it sits.
nonisolated package struct RowAvatar: Equatable {
    /// The person's user ID, which picks the default avatar's pair.
    package let user: String
    /// The name the monogram's initials come from.
    package let name: String
    /// The person's picture in the room, which replaces the default avatar once decoded (C28).
    package var photo: MxcUri? = nil
    /// The frame in the row.
    package let frame: NSRect
}

/// A voter's face on a poll answer (DESIGN C44): a 16 pt avatar before the answer's count.
nonisolated package struct PollFace: Equatable {
    /// The voter's user ID, which picks the default avatar's pair.
    package let user: String
    /// Their picture in the room, which replaces the default avatar once decoded (C28).
    package let photo: MxcUri?
    /// The frame in the row.
    package let frame: NSRect
}

/// Whether a row is the root of the thread open beside the conversation (Slack tints it while its thread is open).
nonisolated package enum ThreadOpening: Sendable, Equatable {
    /// It is not, or no thread is open.
    case closed
    /// Its thread is open in the thread card.
    case openBeside
}

/// Whether a row shows the states that hover or keyboard selection reveal: a continuation's time in the gutter.
nonisolated package enum RowReveal: Sendable, Equatable {
    /// At rest.
    case resting
    /// Hovered or selected.
    case revealed
}

/// The short texts and marks of a transcript row and where they sit (DESIGN C40, C45, C46, 3.12). A sent or read
/// message shows nothing under it, as in Slack: its delivery and its readers are in its More actions menu
/// (`MessageMenuReceipts`, owner 2026-11-08); only a failed message has a line under it.
nonisolated package enum TimelineRowLines {
    /// The width of the gutter time, right-aligned to the avatar column's trailing edge.
    static let gutterTimeWidth: CGFloat = 48
    /// The name to the name row's time.
    static let nameToTime: CGFloat = 6

    /// The lines of `item` in a row of `width` and `height` (tests read the texts).
    package static func lines(for item: TimelineItem, width: CGFloat, height: CGFloat, context: TimelineRowContext) -> [RowLine] {
        drawing(for: item, width: width, height: height, context: context, reveal: .resting).lines
    }

    /// Everything `item`'s row draws itself in a row of `width` and `height`; `thread` says whether the row is the root
    /// of the thread open beside the conversation, which Slack tints; `badgeSlot`, where the name row's badge slot starts
    /// when something stands between it and the time (a rich reply's context, `contextToBadge` before it), else 6 pt after
    /// the time.
    package static func drawing(
        for item: TimelineItem, width: CGFloat, height: CGFloat, context: TimelineRowContext, reveal: RowReveal, thread: ThreadOpening = .closed,
        badgeSlot: CGFloat? = nil
    ) -> RowDrawing {
        let textWidth = TimelineRowMetrics.textWidth(inTableOf: width)
        switch TimelineRowMetrics.kind(of: item) {
        case .message, .media, .file, .notice, .poll:
            guard let header = TimelineRowHeader.header(of: item.content) else {
                return RowDrawing()
            }
            var drawing = RowDrawing()
            tint(width: width, height: height, reveal: reveal, thread: thread, into: &drawing)
            nameRow(
                of: item, sender: TimelineText.sender(header.senderLabel).revealForDisplay(), user: header.sender.rawValue, photo: header.senderAvatar,
                time: header.time, textWidth: textWidth, reveal: reveal, locale: context.locale, into: &drawing)
            badges(of: item, header: header, at: badgeSlot, into: &drawing)
            body(of: item, textWidth: textWidth, context: context, into: &drawing)
            // A reaction, edit or deletion of the message held for want of a connection: the unsent message's line.
            if let words = SendingFixes.heldWords(of: item) {
                failureLine(words, fixes: SendingFixes.of(item), rowHeight: height, textWidth: textWidth, into: &drawing)
            }
            return drawing
        case .echo:
            guard case .outgoing(let echo) = item.content else {
                return RowDrawing()
            }
            var drawing = RowDrawing()
            let sender = item.placement.ownSender.map { TimelineText.sender($0.label).revealForDisplay() } ?? L10n.timelineYou()
            nameRow(
                of: item, sender: sender, user: item.placement.ownSender?.user.rawValue ?? sender, photo: item.placement.ownSender?.avatar,
                time: echo.stamp?.time ?? "", textWidth: textWidth, reveal: reveal, locale: context.locale, into: &drawing)
            // An upload cancelled after its file reached the server: the quiet notice takes the message's place.
            if case .notice(let title, let text) = SendingState(echo) {
                cancelNotice(
                    title: title, text: text, fixes: SendingFixes.of(item), top: TimelineRowMetrics.contentTop(of: item), textWidth: textWidth,
                    into: &drawing)
                return drawing
            }
            if let media = echo.media {
                echoMedia(media, of: item, name: echo.body?.revealForDisplay() ?? "", phase: echo.phase, rowHeight: height, textWidth: textWidth, into: &drawing)
            }
            // Slack's quiet sending look: a message on its way says nothing under it (its text greys after 2 s,
            // `PendingLook`); only a failed one gets a line.
            if case .failure(let words) = SendingState(echo) {
                failureLine(words, fixes: SendingFixes.of(item), rowHeight: height, textWidth: textWidth, into: &drawing)
            } else if case .tooLate = echo.deleteRefused {
                quietLine(L10n.timelineDeleteRefused(), rowHeight: height, textWidth: textWidth, into: &drawing)
            } else if let wait = echo.heldAct?.wait, wait != .held, case .status(let words) = SendingState(echo) {
                // A room act waiting behind something of its room not sent: why it has not gone, which nothing else says.
                quietLine(words, rowHeight: height, textWidth: textWidth, into: &drawing)
            }
            return drawing
        case .roomChange:
            // Slack's channel change (`messages/033`, `034`, the 2026 gallery's "joined #social."): the actor's name row;
            // the sentence is the row's text, in grey.
            guard let header = TimelineRowHeader.header(of: item.content) else {
                return RowDrawing()
            }
            var drawing = RowDrawing()
            nameRow(
                of: item, sender: TimelineText.sender(header.senderLabel).revealForDisplay(), user: header.sender.rawValue, photo: header.senderAvatar,
                time: header.time, textWidth: textWidth, reveal: reveal, locale: context.locale, into: &drawing)
            return drawing
        case .compact:
            if case .call(let call) = item.content, TimelineRowMetrics.isCallStart(call) {
                return callRow(of: item, width: width, textWidth: textWidth, height: height, context: context)
            }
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

    /// The row tint (DESIGN C40): the root of the thread open beside the conversation takes Slack's yellow highlight
    /// across the row, its 3 pt `threadRootBar` drawn by the row view (`TimelineRowView`); hovered or selected, it draws `rowHover` over the
    /// tint, which is opaque in light mode and covers the row view's own hover fill (3.8.1). A message that mentions the
    /// account's user takes no tint: Slack lets the yellow pill carry the mention on a plain row (`messages/023`, `024`),
    /// and the highlight badge says it where no pill does (`badges`).
    private static func tint(width: CGFloat, height: CGFloat, reveal: RowReveal, thread: ThreadOpening, into drawing: inout RowDrawing) {
        guard thread == .openBeside else {
            return
        }
        let row = NSRect(x: 0, y: 0, width: width, height: height)
        drawing.marks.append(RowMark(frame: row, shape: .rounded(radius: 0, fill: .threadRootTint, edge: nil)))
        if reveal == .revealed {
            drawing.marks.append(RowMark(frame: row, shape: RowMark.hoverFill))
        }
    }

    /// The name row's badge slot, 6 pt after the time or at `slot` (after a rich reply's context): the highlight badge,
    /// then the authenticity shield 4 pt after it. A continuation has no name row; a message that draws either starts a
    /// run (`TranscriptRuns`).
    private static func badges(of item: TimelineItem, header: EventHeader, at slot: CGFloat?, into drawing: inout RowDrawing) {
        guard let time = drawing.lines.last(where: { $0.style == .secondary || $0.style == .sender }) else {
            return
        }
        var x = slot ?? (time.style == .secondary ? time.frame.minX + measure(time.text, font: time.style.font) + 6 : time.frame.maxX + 6)
        if header.authorship == .others, mentions(of: item.content).badge == .shown {
            x = highlightBadge(at: x, into: &drawing) + 4
        }
        shield(of: header, at: x, into: &drawing)
    }

    /// The width the name row's badge slot takes for `item`: the highlight badge and the shield, 4 pt apart; zero when
    /// the row draws neither, so a rich reply's context may run to the column's end.
    package static func badgeSlotWidth(of item: TimelineItem) -> CGFloat {
        guard let header = TimelineRowHeader.header(of: item.content), item.placement.run == .first else {
            return 0
        }
        var drawing = RowDrawing()
        let start: CGFloat = 0
        drawing.lines = [RowLine(text: "", frame: .zero, style: .sender)]
        badges(of: item, header: header, at: start, into: &drawing)
        return (drawing.marks.map(\.frame.maxX) + drawing.lines.dropFirst().map(\.frame.maxX)).max() ?? 0
    }

    /// The mention facts of a message or media row.
    private static func mentions(of content: TimelineItemContent) -> MentionsOfYou {
        switch content {
        case .message(let message): message.mentionsOfYou
        case .media(let media): media.mentionsOfYou
        default: .unmentioned
        }
    }

    /// The highlight badge at `x` (`MentionsOfYou.badge`, never on the account's own messages): Slack's yellow mention
    /// pill as `@room`'s (`messages/023`, `024`), "@" in `bodyText` on `mentionSelfFill` with 2 pt of fill either side
    /// and 3 pt corners, at the time's size on the name row's baseline, from the line's ascender to its descender.
    /// Returns the pill's trailing edge.
    private static func highlightBadge(at x: CGFloat, into drawing: inout RowDrawing) -> CGFloat {
        let font = RowLineStyle.highlightBadge.font
        let text = "@"
        let width = ceil(measure(text, font: font)) + 1
        let top = top(of: font, onBaseline: nameBaseline)
        let height = ceil(font.ascender - font.descender)
        drawing.marks.append(RowMark(frame: NSRect(x: x, y: top, width: width + 4, height: height), shape: .rounded(radius: 3, fill: .mentionSelfFill, edge: nil)))
        drawing.lines.append(RowLine(text: text, frame: NSRect(x: x + 2, y: top, width: width, height: height + 1), style: .highlightBadge))
        return x + width + 4
    }

    /// The authenticity shield at `x` in the name row's badge slot (DESIGN 3.8.3): `exclamationmark.shield` in
    /// `metaText`, in `failure` for a message another user's device encrypted. Trusted messages draw nothing.
    private static func shield(of header: EventHeader, at x: CGFloat, into drawing: inout RowDrawing) {
        let colour: ColourRole
        switch header.authenticity {
        case .sentInClear(let send):
            notEncrypted(send, at: x, into: &drawing)
            return
        case .notEncrypted, .decrypted(.verified), .decrypted(.sharedByInviter): return
        case .decrypted(.otherUsersDevice): colour = .failure
        case .decrypted(.crossSignedUnverifiedUser), .decrypted(.identitylessDevice), .decrypted(.notCrossSigned), .decrypted(.unauthenticatedSource), .decrypted(.deletedDevice),
            .decrypted(.senderIdentityChanged):
            colour = .metaText
        }
        // Centred on the time's capitals, as quiet as the time itself.
        let timeFont = RowLineStyle.secondary.font
        let centre = nameBaseline - timeFont.capHeight / 2
        drawing.marks.append(
            RowMark(
                frame: NSRect(x: x, y: centre - 7, width: 14, height: 14),
                shape: .symbol(.exclamationmarkShield, size: 11, weight: .regular, colour: colour)))
    }

    /// The "Not encrypted" mark at `x` in the name row's badge slot (A1; the lead's decision of 2026-11-16): `shield.slash`
    /// and "Not encrypted" in `failure`, 3 pt apart, on the time's centre line; its tooltip says what arrived in clear.
    private static func notEncrypted(_ send: ClearSend, at x: CGFloat, into drawing: inout RowDrawing) {
        let timeFont = RowLineStyle.secondary.font
        let centre = nameBaseline - timeFont.capHeight / 2
        let glyph = NSRect(x: x, y: centre - 7, width: 14, height: 14)
        drawing.marks.append(RowMark(frame: glyph, shape: .symbol(.shieldSlash, size: 11, weight: .regular, colour: .failure)))
        let words = L10n.timelineNotEncryptedMark()
        let font = RowLineStyle.failure.font
        let width = ceil(measure(words, font: font)) + 1
        let height = ceil(font.ascender - font.descender)
        let text = NSRect(x: glyph.maxX + 3, y: top(of: font, onBaseline: nameBaseline), width: width, height: height + 1)
        drawing.lines.append(RowLine(text: words, frame: text, style: .failure))
        let help: String
        switch send {
        case .message: help = L10n.timelineNotEncryptedMessage()
        case .ignoredEdit: help = L10n.timelineNotEncryptedEdit()
        }
        drawing.notEncrypted = NotEncryptedMark(frame: glyph.union(text), help: help)
    }

    /// `sender` within `width` with the user ID after a look-alike name kept whole ("Alice Smi… (@mallory:evil.org)"): the
    /// name gives way first, since the ID is what tells two people of alike names apart (hostile-input A8); any other
    /// name is left to the line's own truncation.
    package static func fitted(_ sender: String, user: String, font: NSFont, width: CGFloat) -> String {
        let suffix = " (\(user))"
        guard sender.hasSuffix(suffix), measure(sender, font: font) > width else {
            return sender
        }
        var name = String(sender.dropLast(suffix.count))
        while !name.isEmpty, measure(name + "…" + suffix, font: font) > width {
            name.removeLast()
        }
        return name.isEmpty ? String(suffix.dropFirst()) : name + "…" + suffix
    }

    /// The baseline of the name row and of a message's first body line, from the line's top: Slack's 22 pt line holds
    /// its 15 pt text with the extra space split above and below.
    static func baseline(inLineOf height: CGFloat, font: NSFont) -> CGFloat {
        (height - (font.ascender - font.descender)) / 2 + font.ascender
    }

    /// The name row's baseline from the top of a run's first row.
    static var nameBaseline: CGFloat {
        TimelineRowMetrics.runTop + baseline(inLineOf: TimelineRowMetrics.headerHeight, font: RowLineStyle.sender.font)
    }

    /// The top of a line of `font` whose baseline is `baseline`.
    static func top(of font: NSFont, onBaseline baseline: CGFloat) -> CGFloat {
        baseline - font.ascender
    }

    /// The baseline of a removed message's sentence in `font`: its capitals centred on the 36 pt tile beside it, as
    /// Slack's tombstone centres its sentence on the trash tile (`messages/020`, `states/076`), whatever the font's size.
    static func tombstoneBaseline(of font: NSFont) -> CGFloat {
        TimelineRowMetrics.avatarTop + TimelineRowMetrics.avatarSide / 2 + font.capHeight / 2
    }

    /// A continuation's gutter time as Slack shows it (`messages/008`, `013`): the hour and minute without the day
    /// period ("4:43"), in the user's locale, calendar and time zone.
    static func gutterTime(of instant: ServerInstant, locale: Locale) -> String {
        let calendar = Calendar.autoupdatingCurrent
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .hour(.defaultDigits(amPM: .omitted)).minute(.twoDigits)
        return TimeFormatter.date(of: instant).formatted(style)
    }

    /// The full date and time of a message, its time's tooltip (C40, Slack's `messages/012`): "Wednesday, October 28,
    /// 2026 at 9:44:12 AM" in the user's locale, calendar and time zone.
    package static func fullTime(of instant: ServerInstant, locale: Locale) -> String {
        let calendar = Calendar.autoupdatingCurrent
        return TimeFormatter.date(of: instant).formatted(Date.FormatStyle(date: .complete, time: .standard, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
    }

    /// The name row of a run's first row (avatar, name, time) or a continuation's gutter time.
    private static func nameRow(
        of item: TimelineItem, sender: String, user: String, photo: MxcUri?, time: String, textWidth: CGFloat, reveal: RowReveal, locale: Locale,
        into drawing: inout RowDrawing
    ) {
        let leading = TimelineRowMetrics.textLeading
        switch item.placement.run {
        case .first:
            drawing.avatar = RowAvatar(
                user: user, name: sender, photo: photo,
                frame: NSRect(
                    x: TimelineRowMetrics.leadingInset, y: TimelineRowMetrics.avatarTop, width: TimelineRowMetrics.avatarSide,
                    height: TimelineRowMetrics.avatarSide))
            let nameFont = RowLineStyle.sender.font
            let timeFont = RowLineStyle.secondary.font
            let timeWidth = time.isEmpty ? 0 : ceil(measure(time, font: timeFont)) + 2
            let shown = fitted(sender, user: user, font: nameFont, width: max(textWidth - timeWidth - nameToTime, 0) - 1)
            let nameWidth = min(ceil(measure(shown, font: nameFont)) + 1, max(textWidth - timeWidth - nameToTime, 0))
            let nameHeight = ceil(nameFont.ascender - nameFont.descender) + 1
            drawing.lines.append(
                RowLine(text: shown, frame: NSRect(x: leading, y: top(of: nameFont, onBaseline: nameBaseline), width: nameWidth, height: nameHeight), style: .sender))
            if !time.isEmpty {
                let timeHeight = ceil(timeFont.ascender - timeFont.descender) + 1
                let frame = NSRect(x: leading + nameWidth + nameToTime, y: top(of: timeFont, onBaseline: nameBaseline), width: timeWidth, height: timeHeight)
                let line = RowLine(text: time, frame: frame, style: .secondary)
                drawing.lines.append(line)
                drawing.time = line
            }
        case .continuation:
            guard reveal == .revealed, let header = TimelineRowHeader.header(of: item.content) else {
                return
            }
            let font = RowLineStyle.gutterTime.font
            let baseline = TimelineRowMetrics.continuationTop + baseline(inLineOf: TimelineRowMetrics.noticeHeight, font: bodyFont)
            let trailing = TimelineRowMetrics.leadingInset + TimelineRowMetrics.avatarSide
            let frame = NSRect(x: trailing - gutterTimeWidth, y: top(of: font, onBaseline: baseline), width: gutterTimeWidth, height: ceil(font.ascender - font.descender) + 1)
            let line = RowLine(text: gutterTime(of: header.timestamp, locale: locale), frame: frame, style: .gutterTime, alignment: .trailing)
            drawing.lines.append(line)
            drawing.time = line
        }
    }

    /// The body a notice or media row draws itself: a decryption state's shield and words, a location or poll's line,
    /// or media's file name line.
    private static func body(of item: TimelineItem, textWidth: CGFloat, context: TimelineRowContext, into drawing: inout RowDrawing) {
        let leading = TimelineRowMetrics.textLeading
        let line = TimelineRowMetrics.contentTop(of: item)
        // A one-line body sits on the baseline the message text would, in its 22 pt line.
        let top = line + (TimelineRowMetrics.noticeHeight - (bodyFont.ascender - bodyFont.descender)) / 2
        let height = ceil(bodyFont.ascender - bodyFont.descender) + 1
        switch item.content {
        case .undecryptable(_, let reason):
            switch UndecryptableText.showing(reason) {
            case .waiting:
                // While a key may still come, the waiting row's words and nothing else (DESIGN 3.8.3).
                drawing.lines.append(
                    RowLine(text: UndecryptableText.line(of: reason) + "…", frame: NSRect(x: leading, y: top, width: textWidth, height: height), style: .placeholder))
            case .unable:
                drawing.marks.append(
                    RowMark(frame: NSRect(x: leading, y: line + 3, width: 16, height: 16), shape: .symbol(.xmarkShield, size: 13, weight: .regular, colour: .metaText)))
                let text = UndecryptableText.line(of: reason)
                if let why = UndecryptableText.link(of: reason) {
                    linkedLine(text, link: why, leading: leading + 20, top: top, height: height, width: max(textWidth - 20, 0), into: &drawing)
                } else {
                    drawing.lines.append(RowLine(text: text, frame: NSRect(x: leading + 20, y: top, width: max(textWidth - 20, 0), height: height), style: .placeholder))
                }
            }
            if let history = context.historyKeys, history.row == item.id {
                // Once per conversation, under the newest message from before this Mac: what may bring their keys.
                // Its words wrap at the text column, never cut, and its fix follows the last line, or takes a line of its
                // own when it does not fit there.
                let lineHeight = TimelineRowMetrics.noticeHeight
                // The history block occupies the space after the notice, including the row's bottom padding.
                let blockTop = line + lineHeight + (TimelineRowMetrics.historyKeysAbove + TimelineRowMetrics.runBottom) / 2
                let wordsFont = RowLineStyle.secondary.font
                let linkFont = RowLineStyle.failure.font
                let ascent = max(wordsFont.ascender, linkFont.ascender)
                let descent = min(wordsFont.descender, linkFont.descender)
                let baselineOffset = (lineHeight + ascent + descent) / 2
                let layout = historyKeysLayout(history, width: textWidth)
                for (index, words) in layout.lines.enumerated() {
                    let lineTop = blockTop + CGFloat(index) * lineHeight
                    drawing.lines.append(
                        RowLine(
                            text: words, frame: NSRect(x: leading, y: lineTop, width: textWidth, height: lineHeight),
                            style: .secondary, baseline: lineTop + baselineOffset))
                }
                let linkTop = blockTop + CGFloat(layout.linkLine) * lineHeight
                let linkFrame = NSRect(x: leading + layout.linkX, y: linkTop, width: layout.linkWidth, height: lineHeight)
                drawing.inlineAction = InlineFix(action: history.fix.action, title: history.fix.title, frame: linkFrame, baseline: linkTop + baselineOffset)
            }
        case .unsupported:
            drawing.marks.append(
                RowMark(
                    frame: NSRect(x: leading, y: line + 3, width: 16, height: 16), shape: .symbol(.exclamationmarkCircle, size: 13, weight: .regular, colour: .metaText)))
            drawing.lines.append(
                RowLine(
                    text: TimelineText.summary(of: item.content, context: context), frame: NSRect(x: leading + 20, y: top, width: max(textWidth - 20, 0), height: height),
                    style: .placeholder))
        case .awaitingDecryption:
            drawing.lines.append(
                RowLine(text: L10n.timelineAwaitingDecryption() + "…", frame: NSRect(x: leading, y: top, width: textWidth, height: height), style: .placeholder))
        case .fromUnverifiedDevice:
            linkedLine(TimelineText.summary(of: item.content, context: context), link: .showMessage, leading: leading, top: top, height: height, width: textWidth, into: &drawing)
        case .location(let location) where LocationCard(location) != nil:
            if let card = LocationCard(location) {
                locationCard(card, top: line + TimelineRowMetrics.mediaAbove, textWidth: textWidth, locale: context.locale, into: &drawing)
            }
        case .location(let location) where !location.body.revealForDisplay().isEmpty:
            // The place in the sender's words, as the message's body, not the kind's bare name.
            drawing.lines.append(
                RowLine(text: location.body.revealForDisplay(), frame: NSRect(x: leading, y: top, width: textWidth, height: height), style: .notice))
        case .poll(let poll):
            PollCard(
                item: poll, voting: PollCard.voting(of: poll, context: context), ending: PollCard.ending(of: item, context: context),
                locale: context.locale)
                .draw(top: line + TimelineRowMetrics.mediaAbove, textWidth: textWidth, into: &drawing)
        case .location:
            drawing.lines.append(
                RowLine(text: TimelineText.summary(of: item.content, context: context), frame: NSRect(x: leading, y: top, width: textWidth, height: height), style: .notice))
        case .media(let media) where media.kind == .file || media.kind == .audio:
            fileCard(of: media, top: line + TimelineRowMetrics.mediaAbove, textWidth: textWidth, into: &drawing)
        case .media(let media) where media.kind == .sticker:
            break
        case .media(let media):
            let name = media.media.fileName(body: media.body.revealForDisplay()).value
            let font = RowLineStyle.fileName.font
            let nameWidth = min(ceil(measure(name, font: font)) + 1, max(textWidth - 16, 0))
            let lineTop = line + TimelineRowMetrics.fileNameAbove
            let nameFrame = NSRect(x: leading, y: lineTop, width: nameWidth, height: TimelineRowMetrics.fileNameHeight)
            drawing.lines.append(RowLine(text: name, frame: nameFrame, style: .fileName))
            drawing.opens = nameFrame
            drawing.marks.append(
                RowMark(
                    frame: NSRect(x: leading + nameWidth + 3, y: lineTop + 1, width: 12, height: 14),
                    shape: .symbol(.chevronDown, size: 9, weight: .semibold, colour: .metaText)))
        default:
            break
        }
    }

    /// The line under the newest message from before this Mac in a text column `width` wide: its words broken at their
    /// spaces into lines, the fix after the last of them 8 pt on when it fits there, else at the start of a line of its
    /// own; `lineCount` is the lines the two take, which the row's height counts.
    package static func historyKeysLayout(_ history: HistoryKeysLine, width: CGFloat) -> HistoryKeysLayout {
        let font = RowLineStyle.secondary.font
        let title = history.fix.title
        let linkWidth = min(ceil(measure(title, font: RowLineStyle.failure.font)) + 2, width)
        let lines = wrapped(history.words, font: font, width: width)
        let last = lines.last.map { ceil(measure($0, font: font)) + 1 } ?? 0
        if !lines.isEmpty, last + 8 + linkWidth <= width {
            return HistoryKeysLayout(lines: lines, linkLine: lines.count - 1, linkX: last + 8, linkWidth: linkWidth)
        }
        return HistoryKeysLayout(lines: lines, linkLine: lines.count, linkX: 0, linkWidth: linkWidth)
    }

    /// A notice's sentence in the placeholder's grey italic, as Slack sets a hidden or unreadable message, then `link` in
    /// the link colour: Show Message on a collapsed message, Encryption Settings… on one this Mac cannot decrypt. The
    /// sentence gives way first in a narrow column; the link stays whole, and VoiceOver offers it as the row's action.
    private static func linkedLine(
        _ text: String, link: TimelineRowAction, title: String? = nil, style: RowLineStyle = .placeholder, leading: CGFloat, top: CGFloat, height: CGFloat,
        width: CGFloat, into drawing: inout RowDrawing
    ) {
        let title = title ?? link.title
        let linkWidth = min(ceil(measure(title, font: RowLineStyle.failure.font)) + 2, width)
        let wordsWidth = min(ceil(measure(text, font: style.font)) + 1, max(width - 8 - linkWidth, 0))
        drawing.lines.append(RowLine(text: text, frame: NSRect(x: leading, y: top, width: wordsWidth, height: height), style: style))
        let x = wordsWidth > 0 ? leading + wordsWidth + 8 : leading
        drawing.inlineAction = InlineFix(action: link, title: title, frame: NSRect(x: x, y: top - 1.5, width: linkWidth, height: height + 2))
    }

    /// A file or audio clip's card (DESIGN C42, `rich-content/050`): a 360 x 60 pt card with a hairline edge, a 40 pt
    /// tile in the file type's colour holding the kind's symbol (`fileTile`), the file's name in bold and its kind under
    /// it.
    private static func fileCard(of media: MediaItem, top: CGFloat, textWidth: CGFloat, into drawing: inout RowDrawing) {
        let leading = TimelineRowMetrics.textLeading
        let card = NSRect(x: leading, y: top, width: min(TimelineRowMetrics.fileCardWidth, textWidth), height: TimelineRowMetrics.fileCardHeight)
        drawing.marks.append(RowMark(frame: card, shape: .rounded(radius: 8, fill: .cardBackground, edge: .hairline)))
        drawing.opens = card
        let tile = NSRect(x: card.minX + 10, y: card.minY + 10, width: 40, height: 40)
        let name = media.media.fileName(body: media.body.revealForDisplay()).value
        drawing.marks.append(RowMark(frame: tile, shape: .rounded(radius: 8, fill: fileTile(named: name, audio: media.kind == .audio), edge: nil)))
        let symbol: SymbolName = media.kind == .audio ? .playFill : .docFill
        drawing.marks.append(RowMark(frame: tile, shape: .symbol(symbol, size: 17, weight: .regular, colour: .onPrimary)))
        let textX = tile.maxX + 12
        let textWidth = max(card.maxX - 12 - textX, 0)
        drawing.lines.append(RowLine(text: name, frame: NSRect(x: textX, y: card.minY + 11, width: textWidth, height: 19), style: .fileTitle))
        let detail = media.kind == .audio ? L10n.previewAudio() : fileKindLine(name: name, declared: media.media.info?.mimeType ?? .absent)
        drawing.lines.append(RowLine(text: detail, frame: NSRect(x: textX, y: card.minY + 31, width: textWidth, height: 17), style: .fileName))
    }

    /// A file card's kind line: the name's extension in capitals ("File" without one), or, when the extension is one macOS
    /// runs, installs or mounts, or the declared type differs from the name's, what kind of file it really is
    /// (`ReceivedFileWarning`, hostile-input audit A5).
    static func fileKindLine(name: String, declared: DeclaredMimeType) -> String {
        let fileExtension = (name as NSString).pathExtension.uppercased()
        switch ReceivedFileWarning.of(name: SafeFileName(untrusted: name, sniffedExtension: .unknown), declared: declared) {
        case .runs(let kind): return L10n.timelineFileRunsKind(kind: kind)
        case .typeDiffers(let kind, let declared): return L10n.timelineFileTypeDiffersKind(kind: kind, declared: declared)
        case nil: return fileExtension.isEmpty ? L10n.timelineFileKind() : fileExtension
        }
    }

    /// A received location's card (DESIGN C42): the file card's box and 40 pt tile with `location.fill`, the sender's
    /// description in `fileCardTitle`, the coordinates and accuracy in `fileCardDetail`, and Open in Maps in the link
    /// colour at the trailing end, the row's inline action, which reaches the Maps app only when pressed.
    private static func locationCard(_ card: LocationCard, top: CGFloat, textWidth: CGFloat, locale: Locale, into drawing: inout RowDrawing) {
        let leading = TimelineRowMetrics.textLeading
        let box = NSRect(x: leading, y: top, width: min(TimelineRowMetrics.fileCardWidth, textWidth), height: TimelineRowMetrics.fileCardHeight)
        drawing.marks.append(RowMark(frame: box, shape: .rounded(radius: 8, fill: .cardBackground, edge: .hairline)))
        let tile = NSRect(x: box.minX + 10, y: box.minY + 10, width: 40, height: 40)
        drawing.marks.append(RowMark(frame: tile, shape: .rounded(radius: 8, fill: .fileTileGeneric, edge: nil)))
        drawing.marks.append(RowMark(frame: tile, shape: .symbol(.locationFill, size: 17, weight: .regular, colour: .onPrimary)))
        let textX = tile.maxX + 12
        let title = L10n.actionOpenInMaps()
        let font = RowLineStyle.failure.font
        let buttonWidth = min(ceil(measure(title, font: font)) + 2, max(box.maxX - 12 - textX, 0))
        let buttonHeight = ceil(font.ascender - font.descender) + 3
        let button = NSRect(x: box.maxX - 12 - buttonWidth, y: box.midY - buttonHeight / 2, width: buttonWidth, height: buttonHeight)
        let linesWidth = max(button.minX - 8 - textX, 0)
        drawing.lines.append(RowLine(text: card.title, frame: NSRect(x: textX, y: box.minY + 11, width: linesWidth, height: 19), style: .fileTitle))
        drawing.lines.append(RowLine(text: card.detail(locale: locale), frame: NSRect(x: textX, y: box.minY + 31, width: linesWidth, height: 17), style: .fileName))
        drawing.inlineAction = InlineFix(action: .openInMaps, title: title, frame: button)
    }

    /// The fill of a file card's 40 pt tile, by file type as Slack colours it, never the system accent: a PDF's
    /// `fileTilePDF` (#E01E5A), an audio clip's `fileTileAudio`, any other file's `fileTileGeneric` (#4A99CC).
    package static func fileTile(named name: String, audio: Bool) -> ColourRole {
        if audio {
            return .fileTileAudio
        }
        return (name as NSString).pathExtension.lowercased() == "pdf" ? .fileTilePDF : .fileTileGeneric
    }

    /// The frame of a media row's box: under the file name line, in the text column.
    package static func mediaFrame(of item: TimelineItem, box: CGSize) -> NSRect {
        let top = TimelineRowMetrics.contentTop(of: item) + TimelineRowMetrics.fileNameLine(of: item) + TimelineRowMetrics.mediaAbove
        return NSRect(x: TimelineRowMetrics.textLeading, y: top, width: box.width, height: box.height)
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
            drawing.marks.append(RowMark(frame: tile, shape: .rounded(radius: 8, fill: fileTile(named: name, audio: false), edge: nil)))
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

    /// The line under a message that was not sent, Slack's failed-message look with Fabric's facts (DESIGN 3.12.1, owner
    /// 2026-11-08), in its slot at the row's bottom: the red glyph centred in the avatar column, the words in `failure`
    /// ("Not delivered · Limit reached"), then 8 pt after them the inline fix in `link` where the row offers one and
    /// Delete, a quiet dot between the two. The controls keep their width and the words give way: in a narrow column (the
    /// thread card) long words ("Not sent · Ava Chen and Ben Ortiz changed identity") end in an ellipsis so Delete still
    /// ends inside the text column; the full words stay in the fix menu and the line's VoiceOver label. The words never
    /// give way below their first phrase: in a column too narrow for it and the controls, the inline fix leaves the line,
    /// then Delete, and both stay in the glyph's fix menu.
    private static func failureLine(_ text: String, fixes: SendingFixes?, rowHeight: CGFloat, textWidth: CGFloat, into drawing: inout RowDrawing) {
        let height = TimelineRowMetrics.failureHeight
        let top = rowHeight - TimelineRowMetrics.runBottom - height
        let leading = TimelineRowMetrics.textLeading
        let glyph = NSRect(x: TimelineRowMetrics.leadingInset, y: top + (height - 18) / 2, width: TimelineRowMetrics.avatarSide, height: 18)
        drawing.marks.append(RowMark(frame: glyph, shape: .symbol(.exclamationmarkCircleFill, size: 16, weight: .regular, colour: .destructive)))
        let font = RowLineStyle.failure.font
        let dot = "·"
        let dotFont = RowLineStyle.secondary.font
        let dotWidth = ceil(measure(dot, font: dotFont)) + 1
        func controlWidth(_ title: String) -> CGFloat {
            ceil(measure(title, font: font)) + 2
        }
        // The words never give way below their first phrase ("Not delivered", "Not sent"): in a column too narrow for it
        // and the controls, the inline fix leaves the line first, then Delete; both stay in the glyph's fix menu.
        let head = Self.firstPhrase(of: text)
        let least = min(ceil(measure(head, font: font)) + 1, textWidth)
        var inlineFix = fixes?.inline
        var deletes = fixes?.actions.contains(.deleteUnsent) == true
        func controls() -> CGFloat {
            let fixTitle = inlineFix?.title
            var width = fixTitle.map(controlWidth) ?? 0
            if deletes {
                width += (fixTitle == nil ? 0 : 5 + dotWidth + 5) + controlWidth(L10n.timelineFixDelete())
            }
            return width
        }
        if inlineFix != nil, least + 8 + controls() > textWidth {
            inlineFix = nil
        }
        if deletes, least + 8 + controls() > textWidth {
            deletes = false
        }
        let controlsWidth = controls()
        let room = controlsWidth > 0 ? textWidth - 8 - controlsWidth : textWidth
        let wordsWidth = min(ceil(measure(text, font: font)) + 1, max(room, least))
        drawing.lines.append(RowLine(text: text, frame: NSRect(x: leading, y: top - 1, width: wordsWidth, height: height + 2), style: .failure))
        var trailing = leading + wordsWidth + 8
        func inline(_ action: TimelineRowAction, title: String) -> InlineFix {
            let frame = NSRect(x: trailing, y: top - 2.5, width: controlWidth(title), height: height + 2)
            trailing = frame.maxX
            return InlineFix(action: action, title: title, frame: frame)
        }
        let fix = inlineFix.map { inline($0, title: $0.title) }
        var delete: InlineFix?
        if deletes {
            if fix != nil {
                drawing.lines.append(RowLine(text: dot, frame: NSRect(x: trailing + 5, y: top, width: dotWidth, height: height), style: .secondary))
                trailing += 5 + dotWidth + 5
            }
            delete = inline(.deleteUnsent, title: L10n.timelineFixDelete())
        }
        drawing.failure = FailureControls(fix: fix, delete: delete, glyph: glyph)
    }

    /// The quiet line in the failure line's slot (DESIGN 3.12.3): under a waiting message whose Delete came too late, or
    /// under a room act waiting behind a message not sent. Grey words, no glyph and no control, since nothing failed and
    /// nothing is to choose there.
    private static func quietLine(_ text: String, rowHeight: CGFloat, textWidth: CGFloat, into drawing: inout RowDrawing) {
        let height = TimelineRowMetrics.failureHeight
        let top = rowHeight - TimelineRowMetrics.runBottom - height
        let width = min(ceil(measure(text, font: RowLineStyle.secondary.font)) + 1, textWidth)
        drawing.lines.append(RowLine(text: text, frame: NSRect(x: TimelineRowMetrics.textLeading, y: top - 1, width: width, height: height + 2), style: .secondary))
    }

    /// The first phrase of a failure line's words, which never gives way: the words before " · " ("Not delivered"), or
    /// the first sentence of words written as sentences ("Not sent. There was no connection for over an hour.").
    static func firstPhrase(of text: String) -> String {
        if let dot = text.range(of: " · ") {
            return String(text[..<dot.lowerBound])
        }
        if let stop = text.range(of: ". ") {
            return String(text[..<stop.upperBound]).trimmingCharacters(in: .whitespaces)
        }
        return text
    }

    /// The title line of a cancelled upload's notice.
    static let noticeTitleLine: CGFloat = 22
    /// One line of a cancelled upload's explanation.
    static let noticeTextLine: CGFloat = 18

    /// The height of a cancelled upload's notice in a text column of `textWidth`: its title line, then its explanation
    /// wrapped at its spaces onto as many lines as the column needs, so nothing of it is cut off in a narrow window.
    package static func noticeHeight(title: String, text: String, textWidth: CGFloat) -> CGFloat {
        noticeTitleLine + CGFloat(wrapped(text, font: RowLineStyle.summary.font, width: textWidth).count) * noticeTextLine
    }

    /// `text` broken at its spaces into lines no wider than `width` in `font`; a word wider than the column keeps a
    /// line of its own.
    static func wrapped(_ text: String, font: NSFont, width: CGFloat) -> [String] {
        var lines: [String] = []
        var current = ""
        for word in text.split(separator: " ") {
            let candidate = current.isEmpty ? String(word) : current + " " + word
            if current.isEmpty || ceil(measure(candidate, font: font)) + 1 <= width {
                current = candidate
            } else {
                lines.append(current)
                current = String(word)
            }
        }
        if !current.isEmpty {
            lines.append(current)
        }
        return lines
    }

    /// The quiet notice where an own message was whose upload the user cancelled after its file reached the server (owner
    /// 2026-11-13): a grey information glyph in the avatar column, a button that opens the notice's menu, the title in
    /// the body's style with Dismiss after it, the one control, then the explanation in grey on the lines it wraps to.
    /// Never red: nothing failed, and the user only needs to know.
    private static func cancelNotice(
        title: String, text: String, fixes: SendingFixes?, top: CGFloat, textWidth: CGFloat, into drawing: inout RowDrawing
    ) {
        let leading = TimelineRowMetrics.textLeading
        let line = noticeTitleLine
        let glyph = NSRect(x: TimelineRowMetrics.leadingInset, y: top + (line - 18) / 2, width: TimelineRowMetrics.avatarSide, height: 18)
        drawing.marks.append(RowMark(frame: glyph, shape: .symbol(.infoCircle, size: 15, weight: .regular, colour: .metaText)))
        let titleFont = RowLineStyle.notice.font
        let dismissFont = RowLineStyle.failure.font
        let dismissTitle = L10n.timelineFixDismiss()
        let dismissWidth = ceil(measure(dismissTitle, font: dismissFont)) + 2
        let offersDismiss = fixes?.inline == .dismissNotice
        let room = offersDismiss ? max(textWidth - 8 - dismissWidth, 0) : textWidth
        let titleWidth = min(ceil(measure(title, font: titleFont)) + 1, room)
        drawing.lines.append(RowLine(text: title, frame: NSRect(x: leading, y: top, width: titleWidth, height: line), style: .notice))
        let dismiss =
            offersDismiss
            ? InlineFix(action: .dismissNotice, title: dismissTitle, frame: NSRect(x: leading + titleWidth + 8, y: top + 1.5, width: dismissWidth, height: line - 4))
            : nil
        for (index, words) in wrapped(text, font: RowLineStyle.summary.font, width: textWidth).enumerated() {
            let frame = NSRect(x: leading, y: top + line + CGFloat(index) * noticeTextLine, width: textWidth, height: noticeTextLine)
            drawing.lines.append(RowLine(text: words, frame: frame, style: .summary))
        }
        drawing.failure = FailureControls(fix: dismiss, delete: nil, glyph: glyph)
    }

    // MARK: Other rows

    /// A system row as Slack's quiet one (`messages/013`, `008`): its 15 pt outline symbol centred in the avatar column,
    /// the 13 pt sentence in the text column and the 12 pt time after it, on one baseline 8 pt into a 20 pt line; a folded
    /// run names who did what ("Ava Chen and 2 others joined.", `RunSentence`) with its first change's time. A sentence
    /// longer than the column wraps at its spaces onto further 20 pt lines, as Slack's quiet rows do, the time after its
    /// last word (`systemLines`), so nothing is cut off in a narrow window. A removed message is Slack's tombstone
    /// (`messages/020`, `states/076`): a 36 pt `tileFill` tile with the trash glyph where the avatar goes and "This message
    /// was deleted." in the body's size beside it, its capitals centred on the tile's height by the font's own measures
    /// (`tombstoneBaseline`), with no name and no time.
    private static func systemRow(of item: TimelineItem, textWidth: CGFloat, height: CGFloat, context: TimelineRowContext) -> RowDrawing {
        var drawing = RowDrawing()
        let leading = TimelineRowMetrics.textLeading
        let summary = TimelineText.summary(of: item.content, context: context)
        if case .redacted = item.content {
            let tile = NSRect(x: TimelineRowMetrics.leadingInset, y: TimelineRowMetrics.avatarTop, width: TimelineRowMetrics.avatarSide, height: TimelineRowMetrics.avatarSide)
            drawing.marks.append(RowMark(frame: tile, shape: .rounded(radius: 6, fill: .tileFill, edge: nil)))
            drawing.marks.append(RowMark(frame: tile, shape: .symbol(.trash, size: 15, weight: .regular, colour: .metaText)))
            // Slack's tombstone names no one and shows no time: "This message was deleted." alone beside the tile, centred on it.
            let font = RowLineStyle.tombstone.font
            let summaryWidth = min(ceil(measure(summary, font: font)) + 1, max(textWidth, 0))
            let lineHeight = ceil(font.ascender - font.descender) + 1
            drawing.lines.append(
                RowLine(
                    text: summary, frame: NSRect(x: leading, y: top(of: font, onBaseline: tombstoneBaseline(of: font)), width: summaryWidth, height: lineHeight),
                    style: .tombstone))
            return drawing
        }
        let time = systemTime(of: item)
        let column = NSRect(x: TimelineRowMetrics.leadingInset, y: 0, width: TimelineRowMetrics.avatarSide, height: TimelineRowMetrics.compactHeight)
        if case .call = item.content {
            // A call's later events take Slack's outlined headphones, as every call surface does.
            drawing.marks.append(RowMark(frame: column, shape: .slackGlyph(.headphones, width: 15, colour: .metaText)))
        } else if let symbol = systemSymbol(of: item.content) {
            drawing.marks.append(RowMark(frame: column, shape: .symbol(symbol, size: 15, weight: .regular, colour: .metaText)))
        }
        let font = RowLineStyle.summary.font
        for run in systemLines(summary: summary, time: time, textWidth: textWidth).runs {
            let baseline = compactTextTop + CGFloat(run.line) * compactLine + Self.baseline(inLineOf: compactLine, font: RowLineStyle.summary.font)
            let runFont = run.style.font
            let frame =
                run.style == .secondary
                ? NSRect(x: leading + run.x, y: top(of: runFont, onBaseline: baseline), width: run.width, height: ceil(runFont.ascender - runFont.descender) + 1)
                : NSRect(x: leading + run.x, y: top(of: font, onBaseline: baseline), width: run.width, height: ceil(font.ascender - font.descender) + 1)
            drawing.lines.append(RowLine(text: run.text, frame: frame, style: run.style))
        }
        return drawing
    }

    /// A call's start drawn as Slack draws a huddle in the conversation (`huddles/038`, `huddles/039`, `huddles/055`): a
    /// message row whose avatar is a 36 pt tile of radius 8 holding Slack's outlined headphones (20 pt), the sentence in
    /// the sender's Bold on the name row and the time after it. While the call rings, connects or runs (`liveCall`) the
    /// tile is `callRowTile` green with white headphones, the LIVE badge (11 pt Bold white on `callLiveBadge`, radius 4)
    /// follows the sentence, and the whole row takes Slack's mint (`callRowLive`); afterwards the tile is `tileFill`
    /// with the headphones in `metaText`, as Slack's "A huddle happened".
    private static func callRow(of item: TimelineItem, width: CGFloat, textWidth: CGFloat, height: CGFloat, context: TimelineRowContext) -> RowDrawing {
        var drawing = RowDrawing()
        let live = context.liveCall == item.id
        if live {
            drawing.marks.append(RowMark(frame: NSRect(x: 0, y: 0, width: width, height: height), shape: .rounded(radius: 0, fill: .callRowLive, edge: nil)))
        }
        let side = TimelineRowMetrics.avatarSide
        let tile = NSRect(x: TimelineRowMetrics.leadingInset, y: TimelineRowMetrics.avatarTop, width: side, height: side)
        drawing.marks.append(RowMark(frame: tile, shape: .rounded(radius: 8, fill: live ? .callRowTile : .tileFill, edge: nil)))
        drawing.marks.append(RowMark(frame: tile, shape: .slackGlyph(.headphones, width: 20, colour: live ? .onPrimary : .metaText)))
        let leading = TimelineRowMetrics.textLeading
        let sentence = TimelineText.summary(of: item.content, context: context)
        let time = TimelineRowHeader.header(of: item.content)?.time ?? ""
        let nameFont = RowLineStyle.sender.font
        let timeFont = RowLineStyle.secondary.font
        let badgeFont = RowLineStyle.liveBadge.font
        let badgeWord = live ? L10n.timelineCallLive() : ""
        let badgeWidth = live ? ceil(measure(badgeWord, font: badgeFont)) + 2 * liveBadgePadding : 0
        let timeWidth = time.isEmpty ? 0 : ceil(measure(time, font: timeFont)) + 2
        let reserved = timeWidth + nameToTime + (live ? badgeWidth + nameToTime : 0)
        let sentenceWidth = min(ceil(measure(sentence, font: nameFont)) + 1, max(textWidth - reserved, 0))
        let nameHeight = ceil(nameFont.ascender - nameFont.descender) + 1
        drawing.lines.append(
            RowLine(text: sentence, frame: NSRect(x: leading, y: top(of: nameFont, onBaseline: nameBaseline), width: sentenceWidth, height: nameHeight), style: .sender))
        var x = leading + sentenceWidth + nameToTime
        if live {
            let badge = NSRect(x: x, y: (nameBaseline - liveBadgeHeight + 3.5).rounded(), width: badgeWidth, height: liveBadgeHeight)
            drawing.marks.append(RowMark(frame: badge, shape: .rounded(radius: 4, fill: .callLiveBadge, edge: nil)))
            let badgeHeight = ceil(badgeFont.ascender - badgeFont.descender) + 1
            drawing.lines.append(
                RowLine(
                    text: badgeWord, frame: NSRect(x: badge.minX, y: (badge.midY - badgeHeight / 2).rounded(), width: badge.width, height: badgeHeight),
                    style: .liveBadge, alignment: .center))
            x = badge.maxX + nameToTime
        }
        if !time.isEmpty {
            drawing.lines.append(
                RowLine(
                    text: time, frame: NSRect(x: x, y: top(of: timeFont, onBaseline: nameBaseline), width: timeWidth, height: ceil(timeFont.ascender - timeFont.descender) + 1),
                    style: .secondary))
        }
        return drawing
    }

    /// The LIVE badge's height (`huddles/038`: 17.5 pt).
    static let liveBadgeHeight: CGFloat = 17
    /// The LIVE badge's padding each side of its word.
    static let liveBadgePadding: CGFloat = 5

    /// The time a system row shows after its sentence: a folded run's first change's, any other row's own.
    private static func systemTime(of item: TimelineItem) -> String {
        switch item.content {
        case .collapsedRun(let run): run.time
        default: TimelineRowHeader.header(of: item.content)?.time ?? ""
        }
    }

    /// A system row's sentence and time laid out on 20 pt lines of `textWidth`: the sentence's words wrap at their spaces
    /// and the time follows its last word, 6 pt after it, on the next line when it does not fit.
    private static func systemLines(summary: String, time: String, textWidth: CGFloat) -> (runs: [InlineFlow.Run], count: Int) {
        var pieces: [InlineFlow.Piece] = [.words(summary, .summary)]
        if !time.isEmpty {
            pieces.append(.unbroken(time, .secondary, gap: nameToTime))
        }
        return InlineFlow(pieces: pieces).lines(width: textWidth)
    }

    /// How many 20 pt lines a system row's sentence and time take in a text column of `textWidth` (DESIGN C46): one in
    /// any window wide enough, more as the column narrows; a removed message keeps its one line.
    package static func systemLineCount(of item: TimelineItem, textWidth: CGFloat) -> Int {
        guard TimelineRowMetrics.kind(of: item) == .compact, let summary = TimelineText.compactSummary(of: item.content) else {
            return 1
        }
        if case .redacted = item.content {
            return 1
        }
        return systemLines(summary: summary, time: systemTime(of: item), textWidth: textWidth).count
    }

    /// A system row's line: 20 pt, 8 pt from the row's top (`messages/013`).
    static let compactLine: CGFloat = 20
    /// The top of a system row's line.
    static var compactTextTop: CGFloat {
        (TimelineRowMetrics.compactHeight - compactLine) / 2
    }

    /// The symbol a system row draws in its avatar column (DESIGN C46, 2.8's system rows); a room change is a sender row
    /// with its actor's avatar instead (`TimelineRowKind.roomChange`). A folded run takes its first sentence's: Slack's
    /// person with a plus for joins and invitations (`messages/013`), the minus for leaves, declines and withdrawals, the
    /// pencil for profile changes.
    private static func systemSymbol(of content: TimelineItemContent) -> SymbolName? {
        switch content {
        case .collapsedRun(let run):
            switch RunSentence.leadingKind(of: run) {
            case .joined?, .invited?: .personBadgePlus
            case .left?, .declined?, .withdrawn?: .personBadgeMinus
            case .profile?: .pencil
            case .other?, nil: .person2
            }
        case .verificationRequest(_, let line): VerificationLineText.symbol(of: line)
        case .boundary: nil
        default: nil
        }
    }

    /// The conversation intro at the top of history (DESIGN 3.8.1): a direct conversation's is Slack's DM intro
    /// (`directIntro`); a room's is the 100 pt avatar with the title beside it, the sentence that says where the
    /// conversation starts and the one line about encryption, absent while the encryption is unknown.
    private static func introRow(textWidth: CGFloat, context: TimelineRowContext) -> RowDrawing {
        var drawing = RowDrawing()
        guard case .known(let intro) = context.intro else {
            return drawing
        }
        let title = introTitle(intro.title, locale: context.locale)
        if intro.isOneToOne {
            directIntro(intro, title: title, presence: context.introPresence, textWidth: textWidth, into: &drawing)
            return drawing
        }
        let leading = TimelineRowMetrics.leadingInset
        let side = TimelineRowMetrics.introAvatarSide
        let avatarTop = TimelineRowMetrics.introAvatarTop
        drawing.introAvatar = IntroAvatar(
            content: .roomMonogram(roomID: intro.room.rawValue, name: title), frame: NSRect(x: leading, y: avatarTop, width: side, height: side))
        let width = TimelineRowMetrics.textLeading - leading + textWidth
        let titleFont = RowLineStyle.introTitle.font
        let titleHeight = ceil(titleFont.ascender - titleFont.descender) + 2
        drawing.lines.append(
            RowLine(
                text: title, frame: NSRect(x: leading + side + 15, y: avatarTop + (side - titleHeight) / 2, width: max(width - side - 15, 0), height: titleHeight),
                style: .introTitle))
        // The sentence's 22 pt line starts 20 pt under the avatar, its text on the body's baseline.
        let sentenceLine = avatarTop + side + 20
        let sentenceTop = top(of: bodyFont, onBaseline: sentenceLine + baseline(inLineOf: 22, font: bodyFont))
        let bodyHeight = ceil(bodyFont.ascender - bodyFont.descender) + 1
        drawing.lines.append(
            RowLine(
                text: L10n.timelineIntroRoom(room: UserText(title)), frame: NSRect(x: leading, y: sentenceTop, width: width, height: bodyHeight), style: .notice))
        encryptionLine(intro.encryption, x: leading, top: sentenceLine + 22 + 6, width: width, into: &drawing)
        return drawing
    }

    /// A direct conversation's intro as Slack draws it (`owner/02`, measured at its 1x scale, where its 15 pt body and
    /// subtitle match Lato 15 to the pixel; `messages/052`): the person's 100 pt avatar; 12 pt after it the person's name
    /// in 18 pt Bold `bodyText` over their name in the room in the body's 15 pt and colour, where Slack puts the display
    /// name ("The colleague" under "The colleague"), 23.5 pt between the baselines, the two lines' block centred on the
    /// avatar (the title alone centred while the person or their name is unknown); 14 pt under the avatar
    /// the sentence on a 22 pt line, "@name" as a mention pill, in `introSentenceText`; the encryption line; then, 17 pt
    /// under the text, the 36 pt View Profile button: a 1 pt `controlEdge` outline with 8 pt corners around 15 pt Bold
    /// `nameText`, 13 pt either side. The person's presence follows the name as Slack's does (`owner/02`'s "The
    /// colleague ○"): a 10 pt ring (away) or dot (online), 9 pt after the name, centred on its capitals; none while they
    /// are offline or their presence is not known (C29).
    private static func directIntro(_ intro: TranscriptIntro, title: String, presence: PresenceMark?, textWidth: CGFloat, into drawing: inout RowDrawing) {
        let leading = TimelineRowMetrics.leadingInset
        let side = TimelineRowMetrics.introAvatarSide
        let avatarTop = TimelineRowMetrics.introAvatarTop
        drawing.introAvatar = IntroAvatar(
            content: intro.person.map { .defaultAvatar(userID: $0) } ?? .personNotKnown, photo: intro.personAvatar,
            frame: NSRect(x: leading, y: avatarTop, width: side, height: side))
        let width = TimelineRowMetrics.textLeading - leading + textWidth
        let titleX = leading + side + 12
        let titleFont = RowLineStyle.introPersonTitle.font
        let subtitleGap: CGFloat = 23.5
        let subtitle = intro.person == nil ? nil : intro.personName
        let block = subtitle == nil ? titleFont.ascender - titleFont.descender : titleFont.ascender + subtitleGap - bodyFont.descender
        let titleBaseline = avatarTop + (side - block) / 2 + titleFont.ascender
        let titleRoom = max(width - side - 12, 0)
        let presenceRoom = presence == nil ? 0 : introPresenceGap + introPresenceSide
        let titleWidth = presence == nil ? titleRoom : min(ceil(measure(title, font: titleFont)) + 1, max(titleRoom - presenceRoom, 0))
        drawing.lines.append(
            RowLine(
                text: title,
                frame: NSRect(
                    x: titleX, y: top(of: titleFont, onBaseline: titleBaseline), width: titleWidth, height: ceil(titleFont.ascender - titleFont.descender) + 1),
                style: .introPersonTitle))
        if let presence {
            let centre = titleBaseline - titleFont.capHeight / 2
            let dot = NSRect(x: titleX + titleWidth - 1 + introPresenceGap, y: centre - introPresenceSide / 2, width: introPresenceSide, height: introPresenceSide)
            let shape: RowMark.Shape =
                switch presence {
                case .online: .rounded(radius: introPresenceSide / 2, fill: .presenceOnline, edge: nil)
                case .away: .ring(width: introPresenceRing, colour: .presenceAway)
                }
            drawing.marks.append(RowMark(frame: dot, shape: shape))
        }
        if let subtitle {
            drawing.lines.append(
                RowLine(
                    text: subtitle.revealForDisplay(),
                    frame: NSRect(
                        x: titleX, y: top(of: bodyFont, onBaseline: titleBaseline + subtitleGap), width: max(width - side - 12, 0),
                        height: ceil(bodyFont.ascender - bodyFont.descender) + 1),
                    style: .notice))
        }
        let sentenceLine = avatarTop + side + TimelineRowMetrics.introSentenceGap
        let sentenceTop = top(of: bodyFont, onBaseline: sentenceLine + baseline(inLineOf: 22, font: bodyFont))
        let lines = introSentence(naming: title, x: leading, top: sentenceTop, width: width, into: &drawing)
        var below = sentenceLine + CGFloat(lines) * 22
        if intro.encryption != .unknown {
            encryptionLine(intro.encryption, x: leading, top: below + 6, width: width, into: &drawing)
            below += 6 + 18
        }
        guard let person = intro.person else {
            return
        }
        let buttonFont = RowLineStyle.introButton.font
        let label = L10n.timelineIntroViewProfile()
        let labelWidth = ceil(measure(label, font: buttonFont))
        let frame = NSRect(
            x: leading, y: below + TimelineRowMetrics.introButtonGap, width: labelWidth + 2 * 13, height: TimelineRowMetrics.introButtonHeight)
        drawing.marks.append(RowMark(frame: frame, shape: .rounded(radius: 8, fill: nil, edge: .controlEdge)))
        let labelBaseline = frame.midY + buttonFont.capHeight / 2
        drawing.lines.append(
            RowLine(
                text: label,
                frame: NSRect(x: frame.minX + 13, y: top(of: buttonFont, onBaseline: labelBaseline), width: labelWidth + 1, height: ceil(buttonFont.ascender - buttonFont.descender) + 1),
                style: .introButton))
        drawing.profileButton = IntroProfileButton(person: person, frame: frame)
    }

    /// The direct intro's presence mark (`owner/02`: a 10 pt ring of 1.5 pt).
    static let introPresenceSide: CGFloat = 10
    /// The ring's stroke.
    static let introPresenceRing: CGFloat = 1.5
    /// The name's end to the presence mark (`owner/02`: 10 pt of ink to ink, the name's advance ending 1 pt past its ink).
    static let introPresenceGap: CGFloat = 9

    /// The intro's one statement about encryption at `top` (owner decision 24): the shield and "Messages here are
    /// end-to-end encrypted.", the slashed shield and "… not encrypted.", or nothing while it is unknown.
    private static func encryptionLine(_ encryption: IntroEncryption, x: CGFloat, top: CGFloat, width: CGFloat, into drawing: inout RowDrawing) {
        switch encryption {
        case .encrypted, .notEncrypted:
            let encrypted = encryption == .encrypted
            drawing.marks.append(
                RowMark(
                    frame: NSRect(x: x, y: top, width: 16, height: 18),
                    shape: .symbol(encrypted ? .checkmarkShield : .shieldSlash, size: 13, weight: .regular, colour: .metaText)))
            drawing.lines.append(
                RowLine(
                    text: encrypted ? L10n.timelineIntroEncrypted() : L10n.timelineIntroNotEncrypted(),
                    frame: NSRect(x: x + 21, y: top, width: max(width - 21, 0), height: 18), style: .summary))
        case .unknown:
            break
        }
    }

    /// A direct conversation's intro sentence as Slack writes it (`owner/02`, `messages/052`): "This conversation is just
    /// between @The colleague and you. Check out their profile to learn more about them.", the person named as a mention
    /// pill, in link blue on the blue pill fill, the words around it in `introSentenceText`, from `x` with its first line's
    /// text at `top`. Every word wraps at its spaces onto 22 pt lines, the words before the name as those after it, and
    /// the pill moves to the next line whole when it does not fit, so a narrow column never squeezes it (`InlineFlow`).
    /// Returns how many lines it took.
    @discardableResult
    private static func introSentence(naming person: String, x: CGFloat, top: CGFloat, width: CGFloat, into drawing: inout RowDrawing) -> Int {
        let parts = introSentenceParts(naming: person)
        let height = ceil(bodyFont.ascender - bodyFont.descender) + 1
        var pieces: [InlineFlow.Piece] = [.words(parts.before, .introSentence)]
        if !parts.name.isEmpty {
            let gap = parts.before.isEmpty || parts.before.hasSuffix(" ") ? measure(" ", font: bodyFont) : 0
            pieces.append(.unbroken(parts.name, .mention, gap: gap))
        }
        pieces.append(.words(parts.after, .introSentence))
        let laid = InlineFlow(pieces: pieces).lines(width: width)
        for run in laid.runs {
            let lineTop = top + CGFloat(run.line) * 22
            if run.unbroken {
                // Slack's pill: 2 pt of fill either side of the name, its 3 pt corners, from the line's ascender to its descender.
                drawing.marks.append(
                    RowMark(
                        frame: NSRect(x: x + run.x - 2, y: lineTop, width: run.width + 4, height: ceil(bodyFont.ascender - bodyFont.descender)),
                        shape: .rounded(radius: 3, fill: .mentionOtherFill, edge: nil)))
            }
            drawing.lines.append(RowLine(text: run.text, frame: NSRect(x: x + run.x, y: lineTop, width: run.width + 1, height: height), style: run.style))
        }
        return laid.count
    }

    /// The sentence's words before the person's name, the name as a mention, and the words after it; the whole sentence
    /// after an empty name when a translation leaves the name out.
    private static func introSentenceParts(naming person: String) -> (before: String, name: String, after: String) {
        let name = "@" + person
        let sentence = L10n.timelineIntroDirect(person: UserText(name))
        guard let range = sentence.range(of: name) else {
            return ("", "", sentence)
        }
        return (String(sentence[..<range.lowerBound]), name, String(sentence[range.upperBound...]))
    }

    /// The height of the intro row at `textWidth` (DESIGN 3.8.1): a room's, and a direct conversation's as `directIntro`
    /// lays it out, with its sentence's lines, its encryption line while the encryption is known and its View Profile
    /// button while the person is, and 40 pt under it, so the button sits 60 pt over the day divider's hairline as in
    /// `owner/02`.
    package static func introHeight(of state: TranscriptIntroState, textWidth: CGFloat, locale: Locale) -> CGFloat {
        guard case .known(let intro) = state, intro.isOneToOne else {
            return TimelineRowMetrics.introHeight
        }
        var drawing = RowDrawing()
        let width = TimelineRowMetrics.textLeading - TimelineRowMetrics.leadingInset + textWidth
        let lines = introSentence(naming: introTitle(intro.title, locale: locale), x: TimelineRowMetrics.leadingInset, top: 0, width: width, into: &drawing)
        var height = TimelineRowMetrics.introAvatarTop + TimelineRowMetrics.introAvatarSide + TimelineRowMetrics.introSentenceGap + CGFloat(lines) * 22
        if intro.encryption != .unknown {
            height += 6 + 18
        }
        if intro.person != nil {
            height += TimelineRowMetrics.introButtonGap + TimelineRowMetrics.introButtonHeight
        }
        return height + TimelineRowMetrics.directIntroBottom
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

    /// A gap row: a centred pill holding its words, a link while it offers to load. A window edge's row draws the same
    /// pill around its words ("Older messages") and its button ("Show Older Messages"), which the row's button shows.
    private static func gapRow(of item: TimelineItem, width: CGFloat, height: CGFloat, context: TimelineRowContext) -> RowDrawing {
        if case .windowEdge(let edge) = item.content {
            let parts = edgePill(edge, width: width, height: height)
            var drawing = RowDrawing()
            drawing.marks.append(RowMark(frame: parts.pill, shape: .rounded(radius: parts.pill.height / 2, fill: .tileFill, edge: nil)))
            drawing.lines.append(RowLine(text: edgeWords(edge), frame: parts.words, style: .summary))
            return drawing
        }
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

    /// The words of a window edge's row (DESIGN 3.8.1).
    package static func edgeWords(_ edge: WindowEdge) -> String {
        switch edge {
        case .older: L10n.timelineOlderMessages()
        case .newer: L10n.timelineNewerMessages()
        }
    }

    /// The title of a window edge's button.
    package static func edgeButtonTitle(_ edge: WindowEdge) -> String {
        switch edge {
        case .older: L10n.timelineShowOlderMessages()
        case .newer: L10n.timelineShowNewerMessages()
        }
    }

    /// A window edge's centred 24 pt pill in a row of `width` and `height`, with the frames of its words and of its
    /// button inside it: the words, 8 pt, then the button's title.
    package static func edgePill(_ edge: WindowEdge, width: CGFloat, height: CGFloat) -> (pill: NSRect, words: NSRect, button: NSRect) {
        let words = ceil(measure(edgeWords(edge), font: RowLineStyle.summary.font)) + 1
        let title = ceil(measure(edgeButtonTitle(edge), font: RowLineStyle.summary.font)) + 1
        let inner = words + 8 + title
        let pill = NSRect(x: ((width - inner) / 2 - 12).rounded(), y: ((height - 24) / 2).rounded(), width: inner + 24, height: 24)
        let wordsFrame = NSRect(x: pill.minX + 12, y: pill.minY + (24 - 18) / 2 + 1, width: words, height: 18)
        let buttonFrame = NSRect(x: wordsFrame.maxX + 8 - 2, y: pill.minY, width: title + 4, height: 24)
        return (pill, wordsFrame, buttonFrame)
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

    /// A day divider as Slack draws it (`messages/012`, `004`): a hairline across the card 20 pt from the band's top
    /// and, centred on it, the day's 24 pt pill: `cardBackground` with a 1 pt `hairline` edge and a soft shadow, the day
    /// in 13 pt Bold 15 pt from its leading edge, and 7 pt after it the chevron, 10 pt from the trailing edge.
    private static func dayDivider(of item: TimelineItem, width: CGFloat, context: TimelineRowContext) -> RowDrawing {
        guard case .daySeparator(let separator) = item.content else {
            return RowDrawing()
        }
        var drawing = RowDrawing()
        let rule = TimelineRowMetrics.dayRuleTop
        drawing.marks.append(RowMark(frame: NSRect(x: 0, y: rule, width: width, height: 1), shape: .rounded(radius: 0, fill: .hairline, edge: nil)))
        let label = DayDividerLabel.text(of: separator, today: context.today, locale: context.locale)
        let pill = datePill(label: label, centredIn: width, on: rule + 0.5)
        drawing.marks += pill.marks
        drawing.lines += pill.lines
        return drawing
    }

    /// The date pill with `label`, centred across `width` with its middle on `middle`: its marks and its label, shared by
    /// the divider and the sticky pill.
    package static func datePill(label: String, centredIn width: CGFloat, on middle: CGFloat) -> (frame: NSRect, marks: [RowMark], lines: [RowLine]) {
        let font = RowLineStyle.separator.font
        let labelWidth = ceil(measure(label, font: font)) + 1
        let pillWidth = datePillLeading + labelWidth + datePillChevronGap + datePillChevron + datePillTrailing
        let pillHeight = TimelineRowMetrics.datePillHeight
        let pill = NSRect(x: ((width - pillWidth) / 2).rounded(), y: middle - pillHeight / 2, width: pillWidth, height: pillHeight)
        let marks = [
            RowMark(frame: pill, shape: .raised(radius: pillHeight / 2, fill: .cardBackground, edge: .hairline)),
            RowMark(
                frame: NSRect(x: pill.minX + datePillLeading + labelWidth + datePillChevronGap, y: pill.minY, width: datePillChevron, height: pillHeight),
                shape: .symbol(.chevronDown, size: 7, weight: .semibold, colour: .bodyText)),
        ]
        let labelHeight = ceil(font.ascender - font.descender)
        let line = RowLine(
            text: label, frame: NSRect(x: pill.minX + datePillLeading, y: pill.midY - labelHeight / 2, width: labelWidth, height: labelHeight + 2),
            style: .separator)
        return (pill, marks, [line])
    }

    /// The date pill's edge to its label (`messages/012`).
    static let datePillLeading: CGFloat = 15
    /// The label to the chevron.
    static let datePillChevronGap: CGFloat = 7
    /// The chevron's box.
    static let datePillChevron: CGFloat = 7
    /// The chevron to the pill's trailing edge.
    static let datePillTrailing: CGFloat = 10

    /// The New line as Slack draws it (`messages/010`, `008`): a 1 pt rule in the New line's colour on the boundary
    /// between two messages, ending 6 pt before "New" at the trailing end, whose middle sits on the rule. The row is the
    /// rule's own point; the label overhangs it.
    private static func newLine(width: CGFloat, height: CGFloat) -> RowDrawing {
        var drawing = RowDrawing()
        let label = L10n.timelineNewLine()
        let font = RowLineStyle.marker.font
        let labelWidth = ceil(measure(label, font: font)) + 1
        let labelX = width - TimelineRowMetrics.trailingInset - labelWidth
        drawing.marks.append(RowMark(frame: NSRect(x: 0, y: 0, width: max(labelX - 6, 0), height: 1), shape: .rounded(radius: 0, fill: .newLine, edge: nil)))
        let labelHeight = ceil(font.ascender - font.descender)
        drawing.lines.append(
            RowLine(text: label, frame: NSRect(x: labelX, y: 0.5 - labelHeight / 2, width: labelWidth, height: labelHeight + 2), style: .marker))
        return drawing
    }

    // MARK: Measuring

    /// The font of the body text the row's own lines line up with.
    private static var bodyFont: NSFont {
        FabricFont.font(.messageBody)
    }

    /// The width `text` takes in `font` on one line.
    package static func measure(_ text: String, font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }
}

/// Where the line under the newest message from before this Mac draws in its column (`TimelineRowLines.historyKeysLayout`).
nonisolated package struct HistoryKeysLayout: Sendable, Equatable {
    /// The words, line by line.
    package let lines: [String]
    /// The line the fix stands on, counted from 0: the last words' line, or the one after it.
    package let linkLine: Int
    /// The fix's distance from the column's leading edge.
    package let linkX: CGFloat
    /// The fix's width.
    package let linkWidth: CGFloat

    /// The lines the words and the fix take together.
    package var lineCount: Int {
        max(lines.count, linkLine + 1)
    }
}

package import AppKit
internal import Foundation
package import FabricComponents
package import FabricCore
internal import FabricE2EE
internal import FabricMedia
internal import FabricProtocol
package import FabricPresentation
internal import FabricStore
internal import FabricStrings
internal import FabricSync
internal import FabricTextLayout

/// What a transcript row draws besides its message text and media (DESIGN C40, C45, C46, 3.12): its short texts, its
/// marks, the avatar of a run's first row and where the media sits, framed with `TimelineRowMetrics` so they line up
/// with the row's height.
nonisolated package struct RowDrawing: Equatable {
    /// The occupied end and baseline of the sender's line, including its time and security badge.
    struct SenderLine: Equatable {
        var end: CGFloat
        let baseline: CGFloat
    }

    var senderLine: SenderLine?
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
    /// The link that opens or closes the events under a grouped activity row.
    var activityDisclosure: RowLine?
    /// The frame of a loading gap's spinner, beside its words (DESIGN 3.8.1).
    package var spinner: NSRect?
    /// The active history request target, measured with its visible reason.
    package var historyAction: NSRect?
    /// The direct conversation intro's View Profile button.
    package var profileButton: IntroProfileButton?
    /// Live actions of an ordinary room on its creation day.
    var setupCards: [IntroSetupCard] = []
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
    /// Each shown answer's tally, its voters' faces and its count together: one target that opens Poll Details and
    /// never votes (B-104).
    package var pollTallies: [NSRect] = []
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
    package let action: TimelineRowAction
    /// Its words.
    package let title: String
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
    package let frame: NSRect
    /// Whether it is an invitation's 72 pt portrait rather than the 100 pt intro avatar.
    package var invitation = false
}

/// The avatar of a run's first row: whose it is and where it sits.
nonisolated package struct RowAvatar: Equatable {
    /// The person's user ID, which picks the default avatar's pair.
    package let user: String
    /// The name the monogram's initials come from.
    package let name: String
    /// The person's picture in the room, which replaces the default avatar once decoded (C28).
    package var photo: MxcUri? = nil
    package let frame: NSRect
}

/// A voter's face on a poll answer (DESIGN C44): a 16 pt avatar before the answer's count.
nonisolated package struct PollFace: Equatable {
    /// The voter's user ID, which picks the default avatar's pair.
    package let user: String
    /// Their picture in the room, which replaces the default avatar once decoded (C28).
    package let photo: MxcUri?
    package let frame: NSRect
}

/// Whether a row is the root of the thread open beside the conversation (Slack tints it while its thread is open).
nonisolated package enum ThreadOpening: Sendable, Equatable {
    /// It is not, or no thread is open.
    case closed
    /// Its thread is open in the thread card.
    case openBeside
}

/// The short texts and marks of a transcript row and where they sit (DESIGN C40, C45, C46, 3.12). A sent or read
/// message shows nothing under it, as in Slack: its delivery and its readers are in its More actions menu
/// (`MessageMenuReceipts`, owner 2026-11-08); only a failed message has a line under it.
nonisolated package enum TimelineRowLines {
    /// The width of the gutter time, right-aligned to the avatar column's trailing edge.
    static let gutterTimeWidth: CGFloat = 48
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
        badgeSlot: CGFloat? = nil, scale: TranscriptScale = .standard, upload: CGImage? = nil
    ) -> RowDrawing {
        let textWidth = TimelineRowMetrics.textWidth(inTableOf: width)
        switch TimelineRowMetrics.kind(of: item) {
        case .message, .media, .file, .notice, .poll:
            guard let header = TimelineRowHeader.header(of: item.content) else {
                return RowDrawing()
            }
            var drawing = RowDrawing()
            tint(width: width, height: height, pinned: header.pinned, thread: thread, into: &drawing)
            pinnedLabel(of: item, pinned: header.pinned, textWidth: textWidth, scale: scale, into: &drawing)
            nameRow(
                of: item, sender: TimelineText.sender(header.senderLabel).revealForDisplay(), aside: header.senderAside?.text, user: header.sender.rawValue,
                photo: header.senderAvatar, time: shownTime(header.time, day: header.day, instant: header.timestamp, context: context), textWidth: textWidth, reveal: reveal,
                context: context, scale: scale, into: &drawing)
            badges(of: item, header: header, at: badgeSlot, scale: scale, into: &drawing)
            body(of: item, textWidth: textWidth, context: context, scale: scale, into: &drawing)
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
                time: echo.stamp.map { shownTime($0.time, day: $0.day, instant: $0.instant, context: context) } ?? "", textWidth: textWidth, reveal: reveal, context: context,
                scale: scale, into: &drawing)
            // An upload cancelled after its file reached the server: the quiet notice takes the message's place.
            if case .notice(let title, let text) = SendingState(echo) {
                cancelNotice(
                    title: title, text: text, fixes: SendingFixes.of(item), top: TimelineRowMetrics.contentTop(of: item, textWidth: textWidth, scale: scale), textWidth: textWidth,
                    into: &drawing)
                return drawing
            }
            let state = SendingState(echo)
            if let caption = SendingState.filesCaption(of: echo) {
                let top = TimelineRowMetrics.contentTop(of: item, textWidth: textWidth, scale: scale) + TimelineRowMetrics.fileNameAbove
                drawing.lines.append(
                    RowLine(
                        text: caption, frame: NSRect(x: TimelineRowMetrics.textLeading, y: top, width: textWidth, height: TimelineRowMetrics.fileNameHeight),
                        style: .fileName))
            }
            if let media = echo.media {
                let failed: Bool = if case .failure = state { true } else { false }
                echoMedia(media, of: item, name: echo.body?.revealForDisplay() ?? "", phase: echo.phase, failed: failed,
                          rowHeight: height, textWidth: textWidth, upload: upload, into: &drawing)
            }
            // An ordinary send has quiet ink. A failed send or one waiting for help has a status line.
            if case .failure(let words) = state {
                failureLine(words, fixes: SendingFixes.of(item), rowHeight: height, textWidth: textWidth, into: &drawing)
            } else if case .tooLate = echo.deleteRefused {
                quietLine(L10n.timelineDeleteRefused(), rowHeight: height, textWidth: textWidth, into: &drawing)
            } else if let words = SendingState.transcriptWait(for: echo) {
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
                of: item, sender: TimelineText.sender(header.senderLabel).revealForDisplay(), aside: header.senderAside?.text, user: header.sender.rawValue,
                photo: header.senderAvatar, time: shownTime(header.time, day: header.day, instant: header.timestamp, context: context), textWidth: textWidth, reveal: reveal,
                context: context, scale: scale, into: &drawing)
            return drawing
        case .compact:
            if case .call(let call) = item.content, TimelineRowMetrics.isCallStart(call) {
                return callRow(of: item, width: width, textWidth: textWidth, height: height, context: context)
            }
            var drawing = systemRow(of: item, textWidth: textWidth, height: height, context: context)
            if case .redacted = item.content, thread == .openBeside {
                // A deleted root whose thread is open keeps Slack's open-thread tint, under its tile.
                drawing.marks.insert(RowMark(frame: NSRect(x: 0, y: 0, width: width, height: height), shape: .rounded(radius: 0, fill: .threadRootTint, edge: nil)), at: 0)
            }
            return drawing
        case .intro:
            return introRow(textWidth: textWidth, context: context)
        case .gap:
            return gapRow(of: item, width: width, height: height, context: context)
        case .daySeparator:
            return RowDrawing()
        case .readMarker:
            return newLine(width: width, height: height)
        }
    }

    // MARK: Message rows

    /// The row tint (DESIGN C40): the root of the thread open beside the conversation takes Slack's yellow highlight
    /// across the row, its 3 pt `threadRootBar` drawn by the row view (`TimelineRowView`); hovered or selected it keeps the
    /// tint unchanged, as Slack's highlighted row does. A pinned message takes Slack's pinned tint, which hover leaves
    /// alone too. A message that mentions the
    /// account's user takes no tint: Slack lets the yellow pill carry the mention on a plain row (`messages/023`, `024`),
    /// and VoiceOver says it where no pill does.
    private static func tint(width: CGFloat, height: CGFloat, pinned: PinnedMark, thread: ThreadOpening, into drawing: inout RowDrawing) {
        let fill: ColourRole
        switch (thread, pinned) {
        case (.openBeside, _): fill = .threadRootTint
        case (_, .pinned): fill = .pinnedTint
        default: return
        }
        let row = NSRect(x: 0, y: 0, width: width, height: height)
        drawing.marks.append(RowMark(frame: row, shape: .rounded(radius: 0, fill: fill, edge: nil)))
    }

    /// Slack's pinned label over a pinned message's name row: its filled tack in `pinnedGlyph` at the avatar column's
    /// trailing side, then "Pinned by you", "Pinned by <name>" or "Pinned" in `pinnedLabel`.
    private static func pinnedLabel(of item: TimelineItem, pinned: PinnedMark, textWidth: CGFloat, scale: TranscriptScale, into drawing: inout RowDrawing) {
        guard case .pinned(let pinner) = pinned, TimelineRowMetrics.lead(of: item, scale: scale) > 0 else {
            return
        }
        let font = FabricFont.font(.pinnedLabel, scale: scale)
        let baseline = (TimelineRowMetrics.pinnedLabelBaseline * scale.factor * 4).rounded() / 4
        let words: String =
            switch pinner {
            case .you: L10n.timelinePinnedByYou()
            case .person(let name): L10n.timelinePinnedBy(pinner: name)
            case .unknown: L10n.timelinePinned()
            }
        let inset = pinnedLabelInset * scale.factor
        let text = fitted(words, font: font, width: max(textWidth - inset - 1, 0))
        let width = ceil(measure(text, font: font)) + 1
        let leading = TimelineRowMetrics.textLeading + inset
        drawing.lines.append(
            RowLine(
                text: text, frame: NSRect(x: leading, y: top(of: font, onBaseline: baseline), width: width, height: ceil(font.ascender - font.descender) + 1),
                style: .pinnedLabel, font: font))
        let side = pinnedTackSide * scale.factor
        let lineTop = pinnedLineTop * scale.factor
        let lineHeight = pinnedLineHeight * scale.factor
        let tackTop = ((lineTop + (lineHeight - side) / 2) * 4).rounded() / 4
        drawing.marks.append(
            RowMark(
                frame: NSRect(x: TimelineRowMetrics.textLeading - pinnedTackGap * scale.factor - side, y: tackTop, width: side, height: side),
                shape: .pinTack(side: side, colour: .pinnedGlyph)))
    }

    /// The text column's leading edge to the pinned label's words, as Slack sets them.
    private static let pinnedLabelInset: CGFloat = 4
    /// The pinned label's tack canvas, centred on the label's line.
    private static let pinnedTackSide: CGFloat = 13
    /// The tack canvas's trailing edge to the text column.
    private static let pinnedTackGap: CGFloat = 4
    private static let pinnedLineTop: CGFloat = 4
    /// The label's line, Slack's line height for its words.
    private static let pinnedLineHeight: CGFloat = 19.5

    /// The name row's badge slot, 6 pt after the time or at `slot` (after a rich reply's context): the authenticity
    /// shield. A continuation has no name row; a message that draws it starts a run (`TranscriptRuns`). A mention of you
    /// with no pill in its body draws nothing here, as Slack's rows draw nothing; VoiceOver still says it.
    private static func badges(of item: TimelineItem, header: EventHeader, at slot: CGFloat?, scale: TranscriptScale = .standard, into drawing: inout RowDrawing) {
        guard item.placement.run == .first, let time = drawing.time ?? drawing.lines.last(where: { $0.style == .secondary || $0.style == .sender }) else {
            return
        }
        let baseline = nameBaseline(at: scale, lead: TimelineRowMetrics.lead(of: item, scale: scale))
        let timeFont = FabricFont.font(.messageTime, scale: scale)
        let x = slot ?? (time.style == .secondary ? time.frame.minX + measure(time.text, font: time.font) + 6 : time.frame.maxX + 6)
        if let badgeEnd = shield(of: header, at: x, baseline: baseline, timeFont: timeFont, into: &drawing) {
            drawing.senderLine?.end = badgeEnd
        }
    }

    /// The width the name row's badge slot takes for `item`: the shield; zero when the row draws none, so a rich reply's
    /// context may run to the column's end.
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


    /// The authenticity shield at `x` in the name row's badge slot (DESIGN 3.8.3): `exclamationmark.shield` in
    /// `metaText`, in `failure` for a message another user's device encrypted. Trusted messages draw nothing.
    private static func shield(of header: EventHeader, at x: CGFloat, baseline: CGFloat, timeFont: NSFont, into drawing: inout RowDrawing) -> CGFloat? {
        let colour: ColourRole
        switch header.authenticity {
        case .sentInClear(let send):
            notEncrypted(send, at: x, baseline: baseline, timeFont: timeFont, into: &drawing)
            return drawing.notEncrypted?.frame.maxX
        case .notEncrypted, .decrypted(.verified), .decrypted(.sharedByInviter): return nil
        case .decrypted(.otherUsersDevice): colour = .failure
        case .decrypted(.crossSignedUnverifiedUser), .decrypted(.identitylessDevice), .decrypted(.notCrossSigned), .decrypted(.unauthenticatedSource), .decrypted(.deletedDevice),
            .decrypted(.senderIdentityChanged):
            colour = .metaText
        }
        // Centred on the time's capitals, as quiet as the time itself.
        let frame = NSRect(x: x, y: baseline - timeFont.capHeight / 2 - 7, width: 14, height: 14)
        drawing.marks.append(RowMark(frame: frame, shape: .symbol(.exclamationmarkShield, size: 11, weight: .regular, colour: colour)))
        return frame.maxX
    }

    /// The "Not encrypted" mark at `x` in the name row's badge slot (A1; the lead's decision of 2026-11-16): `shield.slash`
    /// and "Not encrypted" in `failure`, 3 pt apart, on the time's centre line; its tooltip says what arrived in clear.
    private static func notEncrypted(_ send: ClearSend, at x: CGFloat, baseline: CGFloat, timeFont: NSFont, into drawing: inout RowDrawing) {
        let centre = baseline - timeFont.capHeight / 2
        let glyph = NSRect(x: x, y: centre - 7, width: 14, height: 14)
        drawing.marks.append(RowMark(frame: glyph, shape: .symbol(.shieldSlash, size: 11, weight: .regular, colour: .failure)))
        let words = L10n.timelineNotEncryptedMark()
        let font = RowLineStyle.failure.font
        let width = ceil(measure(words, font: font)) + 1
        let height = ceil(font.ascender - font.descender)
        let text = NSRect(x: glyph.maxX + 3, y: top(of: font, onBaseline: baseline), width: width, height: height + 1)
        drawing.lines.append(RowLine(text: words, frame: text, style: .failure))
        let help: String
        switch send {
        case .message: help = L10n.timelineNotEncryptedMessage()
        case .ignoredEdit: help = L10n.timelineNotEncryptedEdit()
        }
        drawing.notEncrypted = NotEncryptedMark(frame: glyph.union(text), help: help)
    }

    /// Fits a single line and optionally preserves its distinguishing trailing characters.
    package static func fitted(_ name: String, font: NSFont, width: CGFloat, keepsEnd: Bool = false) -> String {
        fit(name, font: font, width: width, keepsEnd: keepsEnd).text
    }

    /// Keep the measurement for layout and hit testing. Search character boundaries so a long
    /// name or disambiguator needs only a handful of text layouts and never splits a grapheme.
    private static func fit(
        _ name: String, font: NSFont, width: CGFloat, keepsEnd: Bool = false, measured: CGFloat? = nil
    ) -> (text: String, width: CGFloat) {
        let full = measured ?? measure(name, font: font)
        guard full > width else { return (name, full) }
        let ellipsis = measure("…", font: font)
        guard width >= ellipsis else { return ("", 0) }
        var best = ("…", ellipsis)
        var low = 1
        var high = name.count - 1
        while low <= high {
            let middle = low + (high - low) / 2
            let text = keepsEnd ? "…" + String(name.suffix(middle)) : String(name.prefix(middle)) + "…"
            let size = measure(text, font: font)
            if size <= width {
                best = (text, size)
                low = middle + 1
            } else {
                high = middle - 1
            }
        }
        return best
    }

    /// The baseline of the name row and of a message's first body line, from the line's top: Slack's 22 pt line holds
    /// its 15 pt text with the extra space split above and below.
    static func baseline(inLineOf height: CGFloat, font: NSFont) -> CGFloat {
        (height - (font.ascender - font.descender)) / 2 + font.ascender
    }

    /// The name row's baseline from the top of a run's first row.
    static var nameBaseline: CGFloat {
        nameBaseline(at: .standard)
    }

    /// The conversation sender and time share the baseline at the selected size, `lead` lower on a pinned message.
    private static func nameBaseline(at scale: TranscriptScale, lead: CGFloat = 0) -> CGFloat {
        let lineHeight = TimelineRowMetrics.nameLineHeight(at: scale)
        let font = FabricFont.font(.senderName, scale: scale)
        // Chrome floors the line's half-leading to a whole point.
        return lead + TimelineRowMetrics.runTop + ((lineHeight - (font.ascender - font.descender)) / 2).rounded(.down) + font.ascender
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

    /// The time a run's first row shows beside its sender: on a pinned message's card with its day, as Slack's cards
    /// write it (`CardTimeLabel`); in a thread's view with its day before it, as Slack's thread pane writes it
    /// (`ThreadTimeLabel`); elsewhere the time alone, under the transcript's day dividers.
    static func shownTime(_ time: String, day: DayStamp?, instant: ServerInstant? = nil, context: TimelineRowContext) -> String {
        if context.datesTimes {
            return CardTimeLabel.text(time: time, day: day, today: context.today, locale: context.locale)
        }
        guard case .thread = context.thread else {
            return time
        }
        return ThreadTimeLabel.text(time: time, day: day, today: context.today, locale: context.locale, instant: instant, now: context.minute)
    }

    /// The name row of a run's first row (avatar, name, time) or a continuation's gutter time.
    private static func nameRow(
        of item: TimelineItem, sender: String, aside: String? = nil, user: String, photo: MxcUri?, time: String, textWidth: CGFloat, reveal: RowReveal,
        context: TimelineRowContext, scale: TranscriptScale, into drawing: inout RowDrawing
    ) {
        let leading = TimelineRowMetrics.textLeading
        switch item.placement.run {
        case .first:
            let lead = TimelineRowMetrics.lead(of: item, scale: scale)
            drawing.avatar = RowAvatar(
                user: user, name: sender, photo: photo,
                frame: NSRect(
                    x: TimelineRowMetrics.leadingInset, y: lead + TimelineRowMetrics.avatarTop, width: TimelineRowMetrics.avatarSide,
                    height: TimelineRowMetrics.avatarSide))
            let nameFont = FabricFont.font(.senderName, scale: scale)
            let timeFont = FabricFont.font(.messageTime, scale: scale)
            let baseline = nameBaseline(at: scale, lead: lead)
            let header = TimelineRowHeader.header(of: item.content)
            let identity = TimelineRowMetrics.identityHeight(of: item, textWidth: textWidth, scale: scale)
            let warningWidth: CGFloat
            if case .sentInClear? = header?.authenticity {
                warningWidth = badgeSlotWidth(of: item) + nameToTime
            } else {
                warningWidth = 0
            }
            let fullNameWidth = measure(sender, font: nameFont)
            // A long relative date shouldn't take the space needed to identify
            // the sender. Keep the precise time on hover and in the spoken label.
            var stamp = time
            var timeInk = time.isEmpty ? 0 : measure(time, font: timeFont)
            let inlineAside = identity > 0 ? nil : aside
            let needed = ceil(fullNameWidth) + 1 + (inlineAside.map { ceil(measure($0, font: timeFont)) + 1 + nameToTime } ?? 0)
            let room = textWidth - warningWidth - needed - nameToTime - 2
            if let header, !context.datesTimes, !time.isEmpty, ceil(timeInk) > room {
                if !header.time.isEmpty && time != header.time {
                    let short = measure(header.time, font: timeFont)
                    if short < timeInk { stamp = header.time; timeInk = short }
                }
                if ceil(timeInk) > room && textWidth < 225 * scale.factor {
                    let clock = gutterTime(of: header.timestamp, locale: context.locale)
                    let short = measure(clock, font: timeFont)
                    if short < timeInk { stamp = clock; timeInk = short }
                }
            }
            let timeWidth = stamp.isEmpty ? 0 : ceil(timeInk) + 2
            let headerWidth = max(textWidth - timeWidth - nameToTime - warningWidth, 0)
            let senderWidth = min(ceil(fullNameWidth) + 1, headerWidth / 2)
            let fittedAside = inlineAside.map { fit($0, font: timeFont, width: headerWidth - senderWidth - nameToTime - 1, keepsEnd: true) }
            let shownAside = fittedAside.flatMap { $0.text.isEmpty || $0.text == "…" ? nil : $0 }
            let asideWidth = shownAside.map { ceil($0.width) + 1 } ?? 0
            let available = max(headerWidth - (shownAside == nil ? 0 : asideWidth + nameToTime), 0)
            let shown = fit(sender, font: nameFont, width: available - 1, measured: fullNameWidth)
            let nameWidth = min(ceil(shown.width) + 1, available)
            let nameHeight = ceil(nameFont.ascender - nameFont.descender) + 1
            drawing.lines.append(
                RowLine(text: shown.text, frame: NSRect(x: leading, y: top(of: nameFont, onBaseline: baseline), width: nameWidth, height: nameHeight),
                        style: .sender, font: nameFont, measuredWidth: shown.width))
            var timeX = leading + nameWidth + nameToTime
            if let aside = shownAside {
                let asideHeight = ceil(timeFont.ascender - timeFont.descender) + 1
                let frame = NSRect(x: timeX, y: top(of: timeFont, onBaseline: baseline), width: asideWidth, height: asideHeight)
                drawing.lines.append(RowLine(text: aside.text, frame: frame, style: .secondary, font: timeFont, measuredWidth: aside.width))
                timeX = frame.maxX + nameToTime
            } else if identity > 0, let aside {
                let detail = fit(aside, font: timeFont, width: textWidth - 1, keepsEnd: true)
                let top = lead + TimelineRowMetrics.runTop + TimelineRowMetrics.nameLineHeight(at: scale)
                let frame = NSRect(x: leading, y: top, width: ceil(detail.width) + 1, height: identity)
                drawing.lines.append(RowLine(text: detail.text, frame: frame, style: .secondary, font: timeFont, measuredWidth: detail.width))
            }
            if !stamp.isEmpty {
                let timeHeight = ceil(timeFont.ascender - timeFont.descender) + 1
                let frame = NSRect(x: timeX, y: top(of: timeFont, onBaseline: baseline), width: timeWidth, height: timeHeight)
                let line = RowLine(text: stamp, frame: frame, style: .secondary, font: timeFont, measuredWidth: timeInk)
                drawing.lines.append(line)
                drawing.time = line
            }
            drawing.senderLine = RowDrawing.SenderLine(end: drawing.lines.last?.frame.maxX ?? leading, baseline: baseline)
        case .continuation:
            guard reveal == .revealed, let header = TimelineRowHeader.header(of: item.content) else {
                return
            }
            let font = RowLineStyle.gutterTime.font
            let baseline = TimelineRowMetrics.continuationTop + baseline(inLineOf: TimelineRowMetrics.noticeHeight, font: bodyFont)
            let trailing = TimelineRowMetrics.leadingInset + TimelineRowMetrics.avatarSide
            let frame = NSRect(x: trailing - gutterTimeWidth, y: top(of: font, onBaseline: baseline), width: gutterTimeWidth, height: ceil(font.ascender - font.descender) + 1)
            let line = RowLine(text: gutterTime(of: header.timestamp, locale: context.locale), frame: frame, style: .gutterTime, alignment: .trailing)
            drawing.lines.append(line)
            drawing.time = line
        }
    }

    /// The body a notice or media row draws itself: a decryption state's shield and words, a location or poll's line,
    /// or media's file name line.
    private static func body(of item: TimelineItem, textWidth: CGFloat, context: TimelineRowContext, scale: TranscriptScale, into drawing: inout RowDrawing) {
        let leading = TimelineRowMetrics.textLeading
        let line = TimelineRowMetrics.contentTop(of: item, textWidth: textWidth, scale: scale)
        // A one-line body sits on the baseline the message text would, in its 22 pt line.
        let top = line + (TimelineRowMetrics.noticeHeight - (bodyFont.ascender - bodyFont.descender)) / 2
        let height = ceil(bodyFont.ascender - bodyFont.descender) + 1
        switch item.content {
        case .undecryptable(_, let reason):
            let words = UndecryptableText.line(of: reason)
            switch UndecryptableText.showing(reason) {
            case .waiting:
                appendCompactNotice(words + "…", leading: leading, top: top, height: height, width: textWidth, into: &drawing)
            case .unable:
                drawing.marks.append(
                    RowMark(
                        frame: TranscriptNoticeLayout.mark(at: CGPoint(x: leading, y: line)),
                        shape: .symbol(.xmarkShield, size: TranscriptNoticeLayout.symbolSize, weight: .regular, colour: .metaText)))
                let inset = TranscriptNoticeLayout.markedTextInset
                appendCompactNotice(words, action: UndecryptableText.link(of: reason),
                                    leading: leading + inset, top: top, height: height, width: textWidth - inset, into: &drawing)
            }
            if let history = context.historyKeys, history.row == item.id {
                let blockTop = line + TimelineRowMetrics.noticeHeight + (TranscriptNoticeLayout.historyGap + TimelineRowMetrics.runBottom) / 2
                appendNotice(historyLayout(history, width: textWidth), action: history.fix.action,
                             style: .secondary, leading: leading, top: blockTop, into: &drawing)
            }
        case .unsupported:
            drawing.marks.append(
                RowMark(
                    frame: TranscriptNoticeLayout.mark(at: CGPoint(x: leading, y: line)),
                    shape: .symbol(.exclamationmarkCircle, size: TranscriptNoticeLayout.symbolSize, weight: .regular, colour: .metaText)))
            let inset = TranscriptNoticeLayout.markedTextInset
            appendCompactNotice(TimelineText.summary(of: item.content, context: context),
                                leading: leading + inset, top: top, height: height, width: textWidth - inset, into: &drawing)
        case .awaitingDecryption:
            appendCompactNotice(L10n.timelineAwaitingDecryption() + "…", leading: leading, top: top, height: height, width: textWidth, into: &drawing)
        case .fromUnverifiedDevice:
            appendCompactNotice(TimelineText.summary(of: item.content, context: context), action: .showMessage,
                                leading: leading, top: top, height: height, width: textWidth, into: &drawing)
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
                    frame: NSRect(x: leading + nameWidth + 3, y: lineTop - 2, width: 20, height: 20),
                    shape: .collapseCaret(side: 20, colour: .fileCaret)))
        default:
            break
        }
    }

    /// The row's measured history explanation and actionable remedy.
    package static func historyLayout(_ history: HistoryKeysLine, width: CGFloat) -> TranscriptNoticeLayout {
        TranscriptNoticeLayout(
            text: history.words, title: history.fix.title, textFont: RowLineStyle.secondary.font,
            linkFont: RowLineStyle.failure.font, width: width, flow: .wrapped)
    }

    /// Measures a replacement message and reserves space for its inline action when offered.
    private static func appendCompactNotice(
        _ text: String, action: TimelineRowAction? = nil, leading: CGFloat, top: CGFloat, height: CGFloat, width: CGFloat, into drawing: inout RowDrawing
    ) {
        let layout = TranscriptNoticeLayout(
            text: text, title: action?.title, textFont: RowLineStyle.placeholder.font,
            linkFont: RowLineStyle.failure.font, width: width, flow: .compact(height: height))
        appendNotice(layout, action: action, style: .placeholder, leading: leading, top: top, into: &drawing)
    }

    /// Places the kit's geometry into the transcript's existing drawing and native action.
    private static func appendNotice(
        _ layout: TranscriptNoticeLayout, action: TimelineRowAction?, style: RowLineStyle, leading: CGFloat, top: CGFloat, into drawing: inout RowDrawing
    ) {
        for line in layout.lines {
            drawing.lines.append(
                RowLine(text: line.text, frame: line.frame.offsetBy(dx: leading, dy: top), style: style, baseline: line.baseline.map { top + $0 }))
        }
        if let action, let link = layout.link {
            drawing.inlineAction = InlineFix(
                action: action, title: link.title, frame: link.frame.offsetBy(dx: leading, dy: top), baseline: link.baseline.map { top + $0 })
        }
    }

    /// A file or audio clip's card (DESIGN C42, Slack's `surfaces/pdf-message-tile.png`): a card with the outline Slack
    /// edges its file cards with, a tile in the file type's colour (`appendFileTile`), the file's name in bold and its
    /// kind under it.
    private static func fileCard(of media: MediaItem, top: CGFloat, textWidth: CGFloat, into drawing: inout RowDrawing) {
        let leading = TimelineRowMetrics.textLeading
        let name = media.media.fileName(body: media.body.revealForDisplay()).value
        let minimum = TimelineRowMetrics.fileCardWidth
        let base = NSRect(x: leading, y: top, width: minimum, height: TimelineRowMetrics.fileCardHeight)
        let controls = fileTileFrame(in: base).maxX - leading + 24
        let preferred = max(minimum, ceil(measure(name, font: RowLineStyle.fileTitle.font)) + controls)
        let card = NSRect(x: leading, y: top, width: min(preferred, textWidth), height: TimelineRowMetrics.fileCardHeight)
        drawing.marks.append(RowMark(frame: card, shape: .rounded(radius: fileCardRadius, fill: .cardBackground, edge: .containerRim)))
        drawing.opens = card
        let tile = fileTileFrame(in: card)
        appendFileTile(tile, name: name, audio: media.kind == .audio, into: &drawing)
        let textX = tile.maxX + 12
        let textWidth = max(card.maxX - 12 - textX, 0)
        drawing.lines.append(RowLine(text: name, frame: fileTitleFrame(x: textX, card: card, width: textWidth), style: .fileTitle))
        let detailFrame = fileDetailFrame(x: textX, card: card, width: textWidth)
        if let voice = media.voice {
            voiceDetail(voice, duration: clockText(media.media.info?.duration), in: detailFrame, into: &drawing)
            return
        }
        let kind = fileKindLine(name: name, declared: media.media.info?.mimeType ?? .absent)
        let detail = media.kind == .audio
            ? [kind, clockText(media.media.info?.duration), byteText(media.media.info?.byteCount)]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            : kind
        drawing.lines.append(RowLine(text: detail, frame: detailFrame, style: .fileName))
    }

    /// A voice message's detail line (C-417, as Slack draws an audio clip): the sender's waveform in the kit's bars and
    /// its length ("0:04") after them, so a short note and a long recording differ before Play.
    private static func voiceDetail(_ voice: VoiceClip, duration: String, in frame: NSRect, into drawing: inout RowDrawing) {
        let durationWidth = duration.isEmpty ? 0 : ceil(measure(duration, font: RowLineStyle.fileName.font)) + 2
        let gap = duration.isEmpty ? 0 : VoiceWaveformMetrics.durationGap
        let waveform = NSRect(x: frame.minX, y: frame.minY, width: max(frame.width - durationWidth - gap, 0), height: frame.height)
        for bar in VoiceWaveformLayout.bars(voice.waveform, in: waveform) {
            drawing.marks.append(RowMark(frame: bar, shape: .rounded(radius: VoiceWaveformMetrics.barRadius, fill: .metaText, edge: nil)))
        }
        if !duration.isEmpty {
            let x = waveform.maxX + gap
            drawing.lines.append(RowLine(text: duration, frame: NSRect(x: x, y: frame.minY, width: durationWidth, height: frame.height), style: .fileName))
        }
    }

    /// A declared size as a person reads it ("1.2 MB"); empty when the message declares none.
    private static func byteText(_ declared: DeclaredByteCount?) -> String {
        guard case .valid(let count)? = declared else {
            return ""
        }
        return ByteCountFormatter.string(fromByteCount: count.value, countStyle: .file)
    }

    /// A declared duration as a clock ("1:15"); empty when the message declares none.
    private static func clockText(_ declared: DeclaredDuration?) -> String {
        guard case .valid(let time)? = declared else {
            return ""
        }
        return ClockText.text(wholeSeconds: time.milliseconds / 1_000)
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
        let box = NSRect(x: leading, y: top, width: min(TimelineRowMetrics.fileCardWidth, textWidth), height: Self.locationCardHeight(card, textWidth: textWidth, locale: locale))
        drawing.marks.append(RowMark(frame: box, shape: .rounded(radius: 8, fill: .cardBackground, edge: .hairline)))
        let tile = NSRect(x: box.minX + 10, y: box.minY + 10, width: 40, height: 40)
        drawing.marks.append(RowMark(frame: tile, shape: .rounded(radius: 8, fill: .fileTileGeneric, edge: nil)))
        drawing.marks.append(RowMark(frame: tile, shape: .symbol(.locationFill, size: 17, weight: .regular, colour: .onPrimary)))
        let textX = tile.maxX + 12
        let title = L10n.actionOpenInMaps()
        let font = RowLineStyle.failure.font
        let buttonWidth = min(ceil(measure(title, font: font)) + 2, max(box.maxX - 12 - textX, 0))
        let buttonHeight = ceil(font.ascender - font.descender) + 3
        let stacks = box.height > TimelineRowMetrics.fileCardHeight
        let buttonY = stacks ? box.maxY - 8 - buttonHeight : box.midY - buttonHeight / 2
        let button = NSRect(x: box.maxX - 12 - buttonWidth, y: buttonY, width: buttonWidth, height: buttonHeight)
        let linesWidth = max((stacks ? box.maxX - 12 : button.minX - 8) - textX, 0)
        drawing.lines.append(RowLine(text: card.title, frame: NSRect(x: textX, y: box.minY + 11, width: linesWidth, height: 19), style: .fileTitle))
        let detail = card.detail(locale: locale)
        let detailLines = stacks ? TranscriptNoticeLayout.wrappedWords(detail, font: RowLineStyle.fileName.font, width: linesWidth) : [detail]
        for (index, words) in detailLines.enumerated() {
            drawing.lines.append(RowLine(
                text: words,
                frame: NSRect(x: textX, y: box.minY + 31 + CGFloat(index) * 17, width: linesWidth, height: 17), style: .fileName))
        }
        drawing.inlineAction = InlineFix(action: .openInMaps, title: title, frame: button)
    }

    /// A narrow location card fits its metadata across the text column and places Maps below it.
    static func locationCardHeight(_ card: LocationCard, textWidth: CGFloat, locale: Locale) -> CGFloat {
        let width = min(TimelineRowMetrics.fileCardWidth, textWidth)
        let full = max(width - 74, 1)
        let font = RowLineStyle.failure.font
        let action = min(ceil(measure(L10n.actionOpenInMaps(), font: font)) + 2, full)
        let measureBesideAction = max(full - 8 - action, 0)
        let detail = card.detail(locale: locale)
        guard max(measure(detail, font: RowLineStyle.fileName.font), measure(card.title, font: RowLineStyle.fileTitle.font)) > measureBesideAction else {
            return TimelineRowMetrics.fileCardHeight
        }
        let lines = TranscriptNoticeLayout.wrappedWords(detail, font: RowLineStyle.fileName.font, width: full)
        let actionHeight = ceil(font.ascender - font.descender) + 3
        return 31 + CGFloat(lines.count) * 17 + 8 + actionHeight + 8
    }

    /// A file card's corner radius, as Slack rounds its file cards.
    static let fileCardRadius: CGFloat = 12

    /// The tile of a file card in `card`: Slack's 36 pt icon, inset by the card's padding and edge, centred down it.
    static func fileTileFrame(in card: NSRect) -> NSRect {
        NSRect(x: card.minX + 13, y: card.minY + floor((card.height - 36) / 2), width: 36, height: 36)
    }

    /// A file card's name line at `x`, `width` wide.
    static func fileTitleFrame(x: CGFloat, card: NSRect, width: CGFloat) -> NSRect {
        NSRect(x: x, y: card.minY + 12, width: width, height: 19)
    }

    /// A file card's kind line at `x`, `width` wide.
    static func fileDetailFrame(x: CGFloat, card: NSRect, width: CGFloat) -> NSRect {
        NSRect(x: x, y: card.minY + 34, width: width, height: 18)
    }

    /// A file card's tile in `tile`: a PDF's red square under Slack's white Acrobat mark, drawn as two fills as Slack's
    /// icon is, and any other file's colour under the kind's symbol.
    static func appendFileTile(_ tile: NSRect, name: String, audio: Bool, into drawing: inout RowDrawing) {
        let fill = fileTile(named: name, audio: audio)
        drawing.marks.append(RowMark(frame: tile, shape: .rounded(radius: 8, fill: fill, edge: nil)))
        if fill == .fileTilePDF {
            drawing.marks.append(RowMark(frame: tile, shape: .pdfMark(side: tile.width, colour: .onPrimary)))
        } else {
            drawing.marks.append(RowMark(frame: tile, shape: .symbol(audio ? .playFill : .docFill, size: 17, weight: .regular, colour: .onPrimary)))
        }
    }

    /// The fill of a file card's tile, by file type as Slack colours it, never the system accent: a PDF's
    /// `fileTilePDF` (#E01E5A), an audio clip's `fileTileAudio`, any other file's `fileTileGeneric` (#4A99CC).
    package static func fileTile(named name: String, audio: Bool) -> ColourRole {
        if audio {
            return .fileTileAudio
        }
        return (name as NSString).pathExtension.lowercased() == "pdf" ? .fileTilePDF : .fileTileGeneric
    }

    /// The frame of a media row's box: under the file name line, in the text column.
    package static func mediaFrame(of item: TimelineItem, textWidth: CGFloat, box: CGSize, scale: TranscriptScale = .standard) -> NSRect {
        let top = TimelineRowMetrics.contentTop(of: item, textWidth: textWidth, scale: scale) + TimelineRowMetrics.fileNameLine(of: item) + TimelineRowMetrics.mediaAbove
        return NSRect(x: TimelineRowMetrics.textLeading, y: top, width: box.width, height: box.height)
    }

    /// The media an echo reserves (DESIGN C42, 3.12.1): a picture's frame of its declared size under its file name, or a
    /// file's card naming the file as the placed row's will, placed from the row's bottom so the row keeps its height
    /// when the placed event replaces it. Each pending tile carries its own progress caption and bar.
    private static func echoMedia(
        _ media: EchoMedia, of item: TimelineItem, name: String, phase: OutgoingPhase, failed: Bool, rowHeight: CGFloat, textWidth: CGFloat,
        upload: CGImage?, into drawing: inout RowDrawing
    ) {
        let bottom = rowHeight - TimelineRowMetrics.runBottom - TimelineRowMetrics.blocksHeight(of: item, reactions: nil, textWidth: textWidth)
        let size = TimelineRowMetrics.echoMediaSize(of: media, textWidth: textWidth)
        let frame = NSRect(x: TimelineRowMetrics.textLeading, y: bottom - size.height, width: size.width, height: size.height)
        let radius: CGFloat = 8
        let share: Double? = if case .uploading(let done, let total) = phase {
            SendingState.uploadShare(done: done, total: total)
        } else {
            nil
        }
        let caption = share.map(SendingState.uploadCaption)
        switch media {
        case .visual:
            drawing.marks.append(RowMark(frame: frame, shape: .rounded(radius: radius, fill: .tileFill, edge: nil)))
            if let upload {
                drawing.marks.append(RowMark(frame: frame, shape: .upload(upload, radius: radius)))
            }
            if let caption {
                let font = RowLineStyle.fileName.font
                let width = ceil(measure(caption, font: font)) + radius * 2
                let height = ceil(font.ascender - font.descender) + radius
                let badge = NSRect(x: frame.minX + radius, y: frame.maxY - radius - height, width: width, height: height)
                if badge.maxX <= frame.maxX - radius, badge.minY >= frame.minY + radius {
                    drawing.marks.append(RowMark(frame: badge, shape: .rounded(radius: height / 2, fill: .cardBackground, edge: .hairline)))
                    drawing.lines.append(RowLine(text: caption, frame: badge, style: .fileName, alignment: .center))
                }
            }
        case .file:
            if failed {
                // The card includes the delivery line and its local actions in the same boundary.
                let group = CGRect(x: frame.minX - radius, y: frame.minY, width: textWidth + radius,
                                   height: rowHeight - frame.minY)
                drawing.marks.append(RowMark(frame: group, shape: .rounded(radius: radius, fill: .cardBackground, edge: .destructive)))
            } else {
                drawing.marks.append(RowMark(frame: frame, shape: .rounded(radius: fileCardRadius, fill: .cardBackground, edge: .containerRim)))
            }
            let tile = fileTileFrame(in: frame)
            appendFileTile(tile, name: name, audio: false, into: &drawing)
            let textX = tile.maxX + 12
            let nameWidth = max(frame.maxX - 12 - textX, 0)
            drawing.lines.append(RowLine(text: name, frame: fileTitleFrame(x: textX, card: frame, width: nameWidth), style: .fileTitle))
            let detail: String
            if failed {
                detail = "Upload failed"
            } else if case .sent = phase {
                detail = fileKindLine(name: name, declared: .absent)
            } else {
                detail = caption ?? L10n.timelineSending()
            }
            drawing.lines.append(
                RowLine(
                    text: detail, frame: fileDetailFrame(x: textX, card: frame, width: nameWidth), style: .fileName))
        }
        guard let share else { return }
        let track = NSRect(x: frame.minX + radius, y: frame.maxY - 3, width: max(frame.width - 2 * radius, 0), height: 3)
        drawing.marks.append(RowMark(frame: track, shape: .rounded(radius: 1.5, fill: .tileFill, edge: nil)))
        drawing.marks.append(
            RowMark(frame: NSRect(x: track.minX, y: track.minY, width: track.width * share, height: 3), shape: .rounded(radius: 1.5, fill: .accent, edge: nil)))
    }

    /// The toolkit measures the same footer for row height and drawing.
    static func deliveryLayout(_ text: String, fixes: SendingFixes?, width: CGFloat) -> DeliveryFeedbackLayout {
        DeliveryFeedbackLayout(
            text: text, font: RowLineStyle.failure.font, dividerFont: RowLineStyle.secondary.font, width: width,
            remedy: fixes?.inline?.title, delete: deleteTitle(fixes))
    }

    /// The row offers Delete only while it can honor the action.
    private static func deleteTitle(_ fixes: SendingFixes?) -> String? {
        fixes?.actions.contains(.deleteUnsent) == true ? L10n.timelineFixDelete() : nil
    }

    /// The row binds its commands to the toolkit's measured delivery footer.
    private static func failureLine(_ text: String, fixes: SendingFixes?, rowHeight: CGFloat, textWidth: CGFloat, into drawing: inout RowDrawing) {
        let layout = deliveryLayout(text, fixes: fixes, width: textWidth)
        let top = rowHeight - TimelineRowMetrics.runBottom - layout.height
        let leading = TimelineRowMetrics.textLeading
        let glyph = DeliveryFeedbackLayout.glyph(in: CGRect(
            x: TimelineRowMetrics.leadingInset, y: top, width: TimelineRowMetrics.avatarSide, height: DeliveryFeedbackLayout.lineHeight))
        drawing.marks.append(RowMark(
            frame: glyph, shape: .symbol(.exclamationmarkCircleFill, size: DeliveryFeedbackLayout.glyphSize, weight: .regular, colour: .destructive)))
        for line in layout.lines {
            drawing.lines.append(RowLine(text: line.text, frame: line.frame.offsetBy(dx: leading, dy: top), style: .failure))
        }
        if let dot = layout.dot {
            drawing.lines.append(RowLine(text: DeliveryFeedbackLayout.divider, frame: dot.offsetBy(dx: leading, dy: top), style: .secondary))
        }
        let inline = fixes?.inline
        let fix = inline.flatMap { action in
            layout.remedy.map { InlineFix(action: action, title: action.title, frame: $0.offsetBy(dx: leading, dy: top)) }
        }
        let delete = deleteTitle(fixes).flatMap { title in
            layout.delete.map { InlineFix(action: .deleteUnsent, title: title, frame: $0.offsetBy(dx: leading, dy: top)) }
        }
        drawing.failure = FailureControls(fix: fix, delete: delete, glyph: glyph)
    }

    /// A held or delayed action uses the same geometry with the secondary ink and no controls.
    private static func quietLine(_ text: String, rowHeight: CGFloat, textWidth: CGFloat, into drawing: inout RowDrawing) {
        let layout = quietLayout(text, width: textWidth)
        let top = rowHeight - TimelineRowMetrics.runBottom - layout.height
        for line in layout.lines {
            drawing.lines.append(RowLine(text: line.text, frame: line.frame.offsetBy(dx: TimelineRowMetrics.textLeading, dy: top), style: .secondary))
        }
    }

    /// The toolkit measures a held or delayed action's line for row height and drawing alike.
    static func quietLayout(_ text: String, width: CGFloat) -> DeliveryFeedbackLayout {
        let font = RowLineStyle.secondary.font
        return DeliveryFeedbackLayout(text: text, font: font, dividerFont: font, width: width)
    }

    /// The title line of a cancelled upload's notice.
    static let noticeTitleLine: CGFloat = 22
    /// One line of a cancelled upload's explanation.
    static let noticeTextLine: CGFloat = 18

    /// The height of a cancelled upload's notice in a text column of `textWidth`: its title line, then its explanation
    /// wrapped at its spaces onto as many lines as the column needs, so nothing of it is cut off in a narrow window.
    package static func noticeHeight(title: String, text: String, textWidth: CGFloat) -> CGFloat {
        noticeTitleLine + CGFloat(TranscriptNoticeLayout.wrappedWords(text, font: RowLineStyle.summary.font, width: textWidth).count) * noticeTextLine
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
        for (index, words) in TranscriptNoticeLayout.wrappedWords(text, font: RowLineStyle.summary.font, width: textWidth).enumerated() {
            let frame = NSRect(x: leading, y: top + line + CGFloat(index) * noticeTextLine, width: textWidth, height: noticeTextLine)
            drawing.lines.append(RowLine(text: words, frame: frame, style: .summary))
        }
        drawing.failure = FailureControls(fix: dismiss, delete: nil, glyph: glyph)
    }

    // MARK: Other rows

    /// A system row as Slack's quiet one (`messages/013`, `008`): its 15 pt outline symbol sits in the avatar column at
    /// the optical centre of the 13 pt sentence. The 12 pt time follows on the same baseline. A folded
    /// run names who did what ("Ava Chen and 2 others joined.", `RunSentence`) with its first change's time. A sentence
    /// longer than the column wraps at its spaces onto further 20 pt lines, as Slack's quiet rows do, the time after its
    /// last word (`systemLines`), so nothing is cut off in a narrow window. A removed message is Slack's tombstone
    /// (`messages/020`, `states/076`): a 36 pt `tombstoneTile` tile with Slack's trash glyph where the avatar goes and "This message
    /// was deleted." in the body's size beside it, its capitals centred on the tile's height by the font's own measures
    /// (`tombstoneBaseline`), with no name and no time.
    private static func systemRow(of item: TimelineItem, textWidth: CGFloat, height: CGFloat, context: TimelineRowContext) -> RowDrawing {
        var drawing = RowDrawing()
        let leading = TimelineRowMetrics.textLeading
        let summary = TimelineText.summary(of: item.content, context: context)
        if case .redacted = item.content {
            let tileTop = TimelineRowMetrics.tombstoneTop(of: item, in: context.thread)
            let tile = NSRect(x: TimelineRowMetrics.leadingInset, y: tileTop, width: TimelineRowMetrics.avatarSide, height: TimelineRowMetrics.avatarSide)
            drawing.marks.append(RowMark(frame: tile, shape: .rounded(radius: 8, fill: .tombstoneTile, edge: nil)))
            drawing.marks.append(RowMark(frame: tile, shape: .trash(side: 20, colour: .tombstoneGlyph)))
            // Slack's tombstone names no one and shows no time: "This message was deleted." alone beside the tile, centred on it.
            let font = RowLineStyle.tombstone.font
            let summaryWidth = min(ceil(measure(summary, font: font)) + 1, max(textWidth, 0))
            let lineHeight = ceil(font.ascender - font.descender) + 1
            drawing.lines.append(
                RowLine(
                    text: summary, frame: NSRect(x: leading, y: top(of: font, onBaseline: tombstoneBaseline(of: font) + tileTop - TimelineRowMetrics.avatarTop), width: summaryWidth, height: lineHeight),
                    style: .tombstone))
            return drawing
        }
        let time = systemTime(of: item)
        let font = RowLineStyle.summary.font
        let firstBaseline = compactTextTop + baseline(inLineOf: compactLine, font: font)
        let inkCentre = firstBaseline - font.xHeight / 2
        let column = NSRect(x: TimelineRowMetrics.leadingInset, y: inkCentre - compactLine / 2, width: TimelineRowMetrics.avatarSide, height: compactLine)
        if case .call = item.content {
            // A call's later events take Slack's outlined headphones, as every call surface does.
            drawing.marks.append(RowMark(frame: column, shape: .slackGlyph(.headphones, width: 15, colour: .metaText)))
        } else if let symbol = systemSymbol(of: item.content) {
            drawing.marks.append(RowMark(frame: column, shape: .symbol(symbol, size: 15, weight: .regular, colour: .metaText)))
        }
        for run in systemLines(of: item, summary: summary, time: time, textWidth: textWidth).runs {
            let baseline = firstBaseline + CGFloat(run.line) * compactLine
            let runFont = run.style.font
            // A point past the run's measured width, so the words drawn as one string never cut short where their widths
            // were measured word by word.
            let frame = NSRect(
                x: leading + run.x, y: top(of: runFont, onBaseline: baseline), width: run.width + 1, height: ceil(runFont.ascender - runFont.descender) + 1)
            if run.style == .link {
                drawing.activityDisclosure = RowLine(text: run.text, frame: frame, style: .link, baseline: baseline)
            } else {
                drawing.lines.append(RowLine(text: run.text, frame: frame, style: run.style))
            }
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
        let summary = TimelineText.summary(of: item.content, context: context)
        let time = TimelineRowHeader.header(of: item.content)?.time ?? ""
        let nameFont = RowLineStyle.sender.font
        let timeFont = RowLineStyle.secondary.font
        let badgeFont = RowLineStyle.liveBadge.font
        let badgeWord = live ? L10n.timelineCallLive() : ""
        let badgeWidth = live ? ceil(measure(badgeWord, font: badgeFont)) + 2 * liveBadgePadding : 0
        let timeWidth = time.isEmpty ? 0 : ceil(measure(time, font: timeFont)) + 2
        let reserved = timeWidth + nameToTime + (live ? badgeWidth + nameToTime : 0)
        let sentenceRoom = max(textWidth - reserved, 0)
        let sentence: String
        if case .call(let call) = item.content, measure(summary, font: nameFont) + 1 > sentenceRoom {
            // Only the caller's name elides. The localized event phrase remains intact.
            let name = TimelineText.sender(call.header.senderLabel).revealForDisplay()
            var low = 0
            var high = name.count
            while low < high {
                let middle = (low + high + 1) / 2
                let candidate = TimelineText.callSummary(call, fittedName: String(name.prefix(middle)) + "…")
                if ceil(measure(candidate, font: nameFont)) + 1 <= sentenceRoom {
                    low = middle
                } else {
                    high = middle - 1
                }
            }
            sentence = TimelineText.callSummary(call, fittedName: String(name.prefix(low)) + "…")
        } else {
            sentence = summary
        }
        let sentenceWidth = min(ceil(measure(sentence, font: nameFont)) + 1, sentenceRoom)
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

    /// A folded run uses the first event named in its sentence.
    private static func systemTime(of item: TimelineItem) -> String {
        switch item.content {
        case .collapsedRun(let run): run.time
        default: TimelineRowHeader.header(of: item.content)?.time ?? ""
        }
    }

    /// A system row's sentence and time laid out on 20 pt lines of `textWidth`: the sentence's words wrap at their spaces
    /// and the time follows its last word, 6 pt after it, on the next line when it does not fit.
    private static func systemLines(of item: TimelineItem, summary: String, time: String, textWidth: CGFloat) -> (runs: [InlineFlow.Run], count: Int) {
        var pieces: [InlineFlow.Piece] = [.words(summary, .summary)]
        if !time.isEmpty {
            pieces.append(.unbroken(time, .secondary, gap: nameToTime))
        }
        if case .collapsedRun(let run) = item.content, !run.rows.isEmpty {
            pieces.append(.unbroken(run.expanded ? L10n.timelineHideActivityEvents() : L10n.timelineShowActivityEvents(), .link, gap: 8))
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
        return systemLines(of: item, summary: summary, time: systemTime(of: item), textWidth: textWidth).count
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
    /// (`directIntro`), an invitation's says who invited the account (`invitationIntro`), and a room's is Slack's
    /// channel foreword (`roomIntro`).
    private static func introRow(textWidth: CGFloat, context: TimelineRowContext) -> RowDrawing {
        var drawing = RowDrawing()
        guard case .known(let intro) = context.intro else {
            return drawing
        }
        let title = introTitle(intro.title, locale: context.locale)
        if let inviter = intro.invitation {
            invitationIntro(intro, inviter: inviter, title: title, textWidth: textWidth, into: &drawing)
            return drawing
        }
        if intro.isOneToOne {
            directIntro(intro, title: title, presence: context.introPresence, textWidth: textWidth, into: &drawing)
            return drawing
        }
        roomIntro(intro, title: title, today: context.today, locale: context.locale, textWidth: textWidth, into: &drawing)
        return drawing
    }

    /// A room's intro as Slack draws its channel foreword (`RoomIntroTokens`, the reference Slack 2026-12-05): the
    /// room's hash, or its padlock while people must be invited or ask, and its name in 28 pt Black `bodyText`; under it
    /// who created the room and when, then "This is the very beginning of the # name room." in `roomIntroText`, the glyph
    /// and the name, in Bold, one piece that never breaks; then the one line about encryption, absent while the
    /// encryption is unknown. A private room's title starts 6 pt before the sentence, as Slack's does.
    private static func roomIntro(
        _ intro: TranscriptIntro, title: String, today: TranscriptToday, locale: Locale, textWidth: CGFloat, into drawing: inout RowDrawing
    ) {
        let leading = TimelineRowMetrics.introInset
        let width = TimelineRowMetrics.introWidth(textWidth: textWidth)
        let glyph: SlackGlyph = intro.access == .closed ? .padlock : .hash
        let box = RoomIntroTokens.titleBox
        let boxX = leading - (glyph == .padlock ? RoomIntroTokens.privateTitleShift : 0)
        let lineTop = RoomIntroTokens.top(at: textWidth)
        let lineHeight = RoomIntroTokens.titleLine
        drawing.marks.append(
            RowMark(
                frame: NSRect(x: boxX, y: lineTop + (lineHeight - box) / 2, width: box, height: box),
                shape: .slackGlyph(glyph, width: RoomIntroTokens.glyphWidth(glyph, box: box), colour: .bodyText)))
        let nameX = boxX + box + RoomIntroTokens.boxToName
        drawing.lines.append(
            RowLine(
                text: title, frame: NSRect(x: nameX, y: lineTop, width: max(leading + width - nameX, 0), height: lineHeight), style: .roomIntroTitle,
                baseline: lineTop + RoomIntroTokens.titleBaseline))
        let sentenceTop = lineTop + lineHeight + RoomIntroTokens.titleToSentence
        let lines = roomIntroSentence(
            intro, today: today, locale: locale, glyph: glyph, x: leading, top: sentenceTop, width: width, into: &drawing)
        let encryptionTop = sentenceTop + CGFloat(lines) * RoomIntroTokens.sentenceLine + RoomIntroTokens.sentenceToEncryption
        encryptionLine(intro.encryption, x: leading, top: encryptionTop, width: width, into: &drawing)
        let textBottom = intro.encryption == .unknown ? encryptionTop - RoomIntroTokens.sentenceToEncryption : encryptionTop + RoomIntroTokens.encryptionLine
        drawing.setupCards = IntroSetupCard.layout(intro.setup, x: leading, after: textBottom, width: width, compact: intro.compactSetup)
    }

    /// A room intro's sentence after `opening` (who created the room, `creationPieces`): the words before the room, its
    /// glyph in a box the words' size and 2 pt after it its name in Bold, as one piece that moves to the next line whole,
    /// and the words after it, every word wrapping at its spaces onto 26.4 pt lines from `top`, each on Slack's baseline.
    /// A creator named as a mention sits on Slack's mention pill, 2 pt of fill either side of the name. Returns how many
    /// lines it took.
    @discardableResult
    private static func roomIntroSentence(
        _ intro: TranscriptIntro, today: TranscriptToday, locale: Locale, glyph: SlackGlyph,
        x: CGFloat, top: CGFloat, width: CGFloat, into drawing: inout RowDrawing
    ) -> Int {
        let box = RoomIntroTokens.sentenceBox
        let lineHeight = RoomIntroTokens.sentenceLine
        let font = RowLineStyle.roomIntroSentence.font
        var pieces = creationPieces(intro.creation, today: today, locale: locale)
        if let pending = intro.pendingGroupInvitations {
            if pending > 0 { pieces.append(.words(" " + L10n.timelineGroupInvitations(count: pending), .roomIntroSentence)) }
        } else {
            let parts = roomIntroSentenceParts(naming: introTitle(intro.title, locale: locale))
            let gap = pieces.isEmpty || parts.before.isEmpty ? "" : " "
            pieces.append(.words(gap + parts.before, .roomIntroSentence))
            if !parts.name.isEmpty {
                let space = parts.before.isEmpty || parts.before.hasSuffix(" ") ? InlineFlow.spaceWidth(in: font) : 0
                pieces.append(.unbroken(parts.name, .roomIntroName, gap: space, lead: box + RoomIntroTokens.boxToName))
            }
            pieces.append(.words(parts.after, .roomIntroSentence))
        }
        let laid = InlineFlow(pieces: pieces).lines(width: width)
        for run in laid.runs {
            let lineTop = top + CGFloat(run.line) * lineHeight
            if run.unbroken, run.style == .roomIntroMention {
                // Slack's member mention: 2 pt of fill either side of the name, its 3 pt corners, from the line's ascender
                // to its descender, as the direct intro's pill.
                let ascender = lineTop + RoomIntroTokens.sentenceBaseline - font.ascender
                let inset = RoomIntroTokens.mentionInset
                drawing.marks.append(
                    RowMark(
                        frame: NSRect(x: x + run.x - inset, y: ascender, width: run.width + 2 * inset, height: font.ascender - font.descender),
                        shape: .rounded(radius: RoomIntroTokens.mentionCorner, fill: .mentionOtherFill, edge: nil)))
            }
            if run.lead > 0 {
                drawing.marks.append(
                    RowMark(
                        frame: NSRect(x: x + run.x, y: lineTop + (lineHeight - box) / 2, width: box, height: box),
                        shape: .slackGlyph(glyph, width: RoomIntroTokens.glyphWidth(glyph, box: box), colour: .roomIntroText)))
            }
            drawing.lines.append(
                RowLine(
                    text: run.text, frame: NSRect(x: x + run.x + run.lead, y: lineTop, width: max(run.width - run.lead, 0) + 1, height: lineHeight),
                    style: run.style, baseline: lineTop + RoomIntroTokens.sentenceBaseline))
        }
        return laid.count
    }

    /// The words a room intro's sentence opens with, saying who created the room and when, as Slack's foreword does: "You
    /// created this room yesterday." in the sentence's words, or another person's "@Sam Taylor created this room on
    /// December 4th." with the person as a mention, their user ID while they have no name; none without a creation.
    private static func creationPieces(_ creation: IntroCreation?, today: TranscriptToday, locale: Locale) -> [InlineFlow.Piece] {
        guard let creation else {
            return []
        }
        let day = DayDividerLabel.inSentence(creation.day, today: today, locale: locale)
        if creation.isOwn {
            let words: String =
                switch day {
                case .today: L10n.timelineIntroCreatedByYouToday()
                case .yesterday: L10n.timelineIntroCreatedByYouYesterday()
                case .on(let date): L10n.timelineIntroCreatedByYouOn(day: date)
                }
            return [.words(words, .roomIntroSentence)]
        }
        let standIn = UserText("\u{FFFC}")
        let sentence: String =
            switch day {
            case .today: L10n.timelineIntroCreatedToday(person: standIn)
            case .yesterday: L10n.timelineIntroCreatedYesterday(person: standIn)
            case .on(let date): L10n.timelineIntroCreatedOn(person: standIn, day: date)
            }
        guard let range = sentence.range(of: "\u{FFFC}") else {
            return [.words(sentence, .roomIntroSentence)]
        }
        // The name's bidirectional isolation stays out of the words around it, which then keep their own spaces.
        let before = String(sentence[..<range.lowerBound]).trimmingCharacters(in: isolationMarks)
        let after = String(sentence[range.upperBound...]).trimmingCharacters(in: isolationMarks)
        let name = creation.name.map { "@" + $0.revealForDisplay() } ?? creation.creator.rawValue
        let gap = before.isEmpty || before.hasSuffix(" ") ? InlineFlow.spaceWidth(in: RowLineStyle.roomIntroSentence.font) : 0
        return [.words(before, .roomIntroSentence), .unbroken(name, .roomIntroMention, gap: gap), .words(after, .roomIntroSentence)]
    }

    /// The room sentence's words before the room's name, the name, and the words after it; the whole sentence after an
    /// empty name when a translation leaves the name out. The sentence is written around a stand-in, so a name that
    /// also appears in the words ("is" in "This is") splits it where the name stands; the name's bidirectional isolation
    /// stays out of the words around it.
    private static func roomIntroSentenceParts(naming room: String) -> (before: String, name: String, after: String) {
        let standIn = "\u{FFFC}"
        let sentence = L10n.timelineIntroRoom(room: UserText(standIn))
        guard let range = sentence.range(of: standIn) else {
            return ("", "", L10n.timelineIntroRoom(room: UserText(room)))
        }
        return (
            String(sentence[..<range.lowerBound]).trimmingCharacters(in: isolationMarks), room,
            String(sentence[range.upperBound...]).trimmingCharacters(in: isolationMarks)
        )
    }

    /// The marks that isolate a sentence's argument for bidirectional text (`L10n`'s user text), trimmed where the
    /// sentence is cut at the argument.
    private static let isolationMarks = CharacterSet(charactersIn: "\u{2066}\u{2067}\u{2068}\u{2069}")

    /// An invitation's intro (DESIGN 3.15.2 with C39's room intro, A80): the 72 pt portrait, the inviter's face for a
    /// direct invitation and the room's monogram otherwise (no picture: an invitation's pictures follow 3.15.1's own-server
    /// rule); 12 pt under it the title in `introTitle`; 4 pt under that the line that says who invited the account, their
    /// name always beside their user ID ("Sam Taylor (@sam:example.org) invited you", hostile-input A6); then the
    /// encryption line 6 pt under it, absent while unknown.
    private static func invitationIntro(_ intro: TranscriptIntro, inviter: InviterName, title: String, textWidth: CGFloat, into drawing: inout RowDrawing) {
        let leading = TimelineRowMetrics.introInset
        let side = TimelineRowMetrics.invitationAvatarSide
        let width = TimelineRowMetrics.introWidth(textWidth: textWidth)
        let layout = invitationLayout(intro, title: title, inviter: inviter, width: width)
        let face: AvatarContent? = intro.direct ? intro.person.map { .defaultAvatar(userID: $0) } : nil
        drawing.introAvatar = IntroAvatar(
            content: face ?? .roomMonogram(roomID: intro.room.rawValue, name: title), photo: face == nil ? nil : intro.personAvatar,
            frame: NSRect(x: leading, y: TimelineRowMetrics.invitationInsets.top, width: side, height: side), invitation: true)
        for (index, words) in layout.titles.enumerated() {
            let frame = NSRect(x: leading, y: layout.title + CGFloat(index) * layout.titleHeight, width: width, height: layout.titleHeight)
            drawing.lines.append(RowLine(text: words, frame: frame, style: .introTitle))
        }
        for (index, words) in layout.details.enumerated() {
            let frame = NSRect(x: leading, y: layout.invited + CGFloat(index) * layout.invitedHeight, width: width, height: layout.invitedHeight)
            drawing.lines.append(RowLine(text: words, frame: frame, style: .notice))
        }
        if let encryption = layout.encryption {
            encryptionLine(intro.encryption, x: leading, top: encryption, width: width, into: &drawing)
        }
    }

    /// Where an invitation's intro puts its parts, top down, and where its last part ends; one place for the drawing and
    /// the row's height, so the two never disagree.
    private static func invitationLayout(_ intro: TranscriptIntro, title name: String, inviter: InviterName, width: CGFloat)
        -> (titles: [String], details: [String], title: CGFloat, titleHeight: CGFloat, invited: CGFloat, invitedHeight: CGFloat,
            encryption: CGFloat?, bottom: CGFloat)
    {
        let gaps = TimelineRowMetrics.invitationGaps
        let titleFont = RowLineStyle.introTitle.font
        let titleHeight = ceil(titleFont.ascender - titleFont.descender) + 2
        let invitedHeight = ceil(bodyFont.ascender - bodyFont.descender) + 1
        let title = TimelineRowMetrics.invitationInsets.top + TimelineRowMetrics.invitationAvatarSide + gaps.title
        let titles = TranscriptNoticeLayout.wrappedLines(name, font: titleFont, width: width, limit: 2)
        let details = TranscriptNoticeLayout.wrappedLines(InviterText.invitedYou(inviter), font: RowLineStyle.notice.font, width: width, limit: 3)
        let invited = title + CGFloat(titles.count) * titleHeight + gaps.body
        let invitedBottom = invited + CGFloat(details.count) * invitedHeight
        guard intro.encryption != .unknown else {
            return (titles, details, title, titleHeight, invited, invitedHeight, nil, invitedBottom)
        }
        let encryption = invitedBottom + gaps.encryption
        // The encryption line's height as `encryptionLine` draws it, so the row ends where its last line does.
        var line = RowDrawing()
        encryptionLine(intro.encryption, x: 0, top: 0, width: .greatestFiniteMagnitude, into: &line)
        let lineHeight = (line.lines.map(\.frame.maxY) + line.marks.map(\.frame.maxY)).max() ?? 0
        return (titles, details, title, titleHeight, invited, invitedHeight, encryption, encryption + lineHeight)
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
        let leading = TimelineRowMetrics.introInset
        let side = TimelineRowMetrics.introAvatarSide
        let avatarTop = TimelineRowMetrics.introAvatarTop
        drawing.introAvatar = IntroAvatar(
            content: intro.person.map { .defaultAvatar(userID: $0) } ?? .personNotKnown, photo: intro.personAvatar,
            frame: NSRect(x: leading, y: avatarTop, width: side, height: side))
        let width = TimelineRowMetrics.introWidth(textWidth: textWidth)
        let titleX = leading + side + 12
        let titleFont = RowLineStyle.introPersonTitle.font
        let subtitleGap: CGFloat = 23.5
        let personName = intro.personName?.revealForDisplay()
        let normalized = personName?.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        let subtitle = intro.person == nil || normalized == title.precomposedStringWithCanonicalMapping ? nil : intro.personName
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
        // The direct conversation header already names a lack of encryption.
        // Keep the affirmative explanation when the conversation is encrypted.
        if intro.encryption == .encrypted {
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
                let inset = RoomIntroTokens.mentionInset
                drawing.marks.append(
                    RowMark(
                        frame: NSRect(x: x + run.x - inset, y: lineTop, width: run.width + 2 * inset, height: ceil(bodyFont.ascender - bodyFont.descender)),
                        shape: .rounded(radius: RoomIntroTokens.mentionCorner, fill: .mentionOtherFill, edge: nil)))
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

    /// The height of the intro row at `textWidth` (DESIGN 3.8.1): a room's as `roomIntro` lays it out, with its
    /// sentence's lines and its encryption line while the encryption is known, to the whole point; and a direct
    /// conversation's as `directIntro` lays it out, with its sentence's lines, its encryption line while the encryption is
    /// known and its View Profile button while the person is, and 40 pt under it, so the button sits 60 pt over the day
    /// divider's hairline as in `owner/02`.
    package static func introHeight(of state: TranscriptIntroState, textWidth: CGFloat, locale: Locale, today: TranscriptToday) -> CGFloat {
        if case .known(let intro) = state, let inviter = intro.invitation {
            let layout = invitationLayout(
                intro, title: introTitle(intro.title, locale: locale), inviter: inviter, width: TimelineRowMetrics.introWidth(textWidth: textWidth))
            return layout.bottom + TimelineRowMetrics.invitationInsets.bottom
        }
        guard case .known(let intro) = state else { return TimelineRowMetrics.introHeight }
        var drawing = RowDrawing()
        let width = TimelineRowMetrics.introWidth(textWidth: textWidth)
        if !intro.isOneToOne {
            let lines = roomIntroSentence(
                intro, today: today, locale: locale, glyph: .hash,
                x: TimelineRowMetrics.introInset, top: 0, width: width, into: &drawing)
            let sentenceBottom = RoomIntroTokens.top(at: textWidth) + RoomIntroTokens.titleLine + RoomIntroTokens.titleToSentence
                + CGFloat(lines) * RoomIntroTokens.sentenceLine
            let encryption = intro.encryption == .unknown ? 0 : RoomIntroTokens.sentenceToEncryption + RoomIntroTokens.encryptionLine
            let bottom = sentenceBottom + encryption
            let cards = IntroSetupCard.layout(intro.setup, x: 0, after: bottom, width: width, compact: intro.compactSetup)
            return ((cards.last?.frame.maxY ?? bottom) + RoomIntroTokens.bottom).rounded(.up)
        }
        let lines = introSentence(naming: introTitle(intro.title, locale: locale), x: TimelineRowMetrics.introInset, top: 0, width: width, into: &drawing)
        var height = TimelineRowMetrics.introAvatarTop + TimelineRowMetrics.introAvatarSide + TimelineRowMetrics.introSentenceGap + CGFloat(lines) * 22
        if intro.encryption == .encrypted {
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
        case .sentence(.heroesAndOthers): RoomListText.title(title, locale: locale)
        case .sentence(.emptyRoom(formerMembers: let names)):
            names.map { $0.revealForDisplay() }.formatted(.list(type: .and).locale(locale))
        case .sentence(.invitation(from: let inviter)): inviter.revealForDisplay()
        case .sentence(.unnamed): L10n.roomTitleUnnamed()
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
            drawing.historyAction = parts.button
            return drawing
        }
        guard case .gap(let gap) = item.content else {
            return RowDrawing()
        }
        var drawing = RowDrawing()
        let state = TimelineText.gapState(gap, activity: context.activity(of: gap.gap), freshness: context.freshness)
        if state == .loading, context.deferredLoadingGap == gap.gap { return drawing }
        let offersAction = gapOffersLoading(gap, context: context)
        if state == .failed, offersAction {
            return failedGap(width: width, height: height, retry: L10n.timelineJumpTryAgain(), date: TimelineText.gapAnchor(gap))
        }
        let text = TimelineText.gapSummary(gap, activity: context.activity(of: gap.gap), freshness: context.freshness)
        let loading = state == .loading
        let pill = gapPill(for: text, width: width, height: height, spinner: loading)
        drawing.marks.append(RowMark(frame: pill, shape: .rounded(radius: pill.height / 2, fill: .tileFill, edge: nil)))
        if !offersAction {
            let inset: CGFloat = loading ? 12 + gapSpinnerSide + 6 : 12
            drawing.lines.append(
                RowLine(text: text, frame: NSRect(x: pill.minX + inset, y: pill.minY + (24 - 18) / 2 + 1, width: pill.width - inset - 12, height: 18), style: .summary))
        } else {
            drawing.historyAction = pill
        }
        if loading {
            drawing.spinner = NSRect(x: pill.minX + 12, y: pill.minY + (pill.height - gapSpinnerSide) / 2, width: gapSpinnerSide, height: gapSpinnerSide)
        }
        return drawing
    }

    /// A failed gap has one separately measured retry and an outlined weather glyph.
    private static func failedGap(width: CGFloat, height: CGFloat, retry: String, date: String?) -> RowDrawing {
        let words = L10n.timelineGapFailureReason() + (date.map { " · After " + $0 } ?? "")
        let font = RowLineStyle.summary.font
        let layout = HistoryGapWeather(
            in: CGRect(x: 0, y: 0, width: width, height: height), reasonWidth: ceil(measure(words, font: font)),
            actionWidth: ceil(measure(retry, font: font)))
        var drawing = RowDrawing()
        drawing.marks.append(RowMark(frame: layout.pill, shape: .rounded(radius: layout.pill.height / 2, fill: .tileFill, edge: nil)))
        drawing.marks.append(
            RowMark(frame: layout.warning, shape: .symbol(.exclamationmarkTriangle, size: HistoryGapWeather.symbolSide, weight: .regular, colour: .metaText)))
        drawing.lines.append(RowLine(text: words, frame: layout.reason, style: .summary))
        drawing.historyAction = layout.retry
        return drawing
    }

    /// The gap row's centred 24 pt pill around `text` in a row of `width` and `height`; while the gap offers loading,
    /// the row's button sits on it and shows the words.
    package static func gapPill(for text: String, width: CGFloat, height: CGFloat, spinner: Bool = false) -> NSRect {
        let textWidth = ceil(measure(text, font: RowLineStyle.summary.font)) + 1 + (spinner ? gapSpinnerSide + 6 : 0)
        let pillWidth = min(width, textWidth + 24)
        return NSRect(x: ((width - pillWidth) / 2).rounded(), y: ((height - 24) / 2).rounded(), width: pillWidth, height: 24)
    }

    /// Retry is available after a failed history request.
    package static func gapOffersLoading(_ gap: GapItem, context: TimelineRowContext) -> Bool {
        TimelineText.gapState(gap, activity: context.activity(of: gap.gap), freshness: context.freshness) == .failed
    }

    /// The words of a window edge's row (DESIGN 3.8.1).
    package static func edgeWords(_ edge: WindowEdge) -> String {
        switch edge {
        case .older: L10n.timelineOlderMessages()
        case .newer: L10n.timelineNewerMessages()
        }
    }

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

    /// The New line as Slack draws it (`messages/010`, `008`): a 1 pt rule in the New line's colour on the boundary
    /// between two messages, ending 6 pt before "New" at the trailing end, whose middle sits on the rule. The row is the
    /// rule's own point; the label overhangs it.
    private static func newLine(width: CGFloat, height: CGFloat) -> RowDrawing {
        var drawing = RowDrawing()
        let label = newLineLabel(width: width)
        let frame = label.frame
        drawing.marks.append(RowMark(frame: NSRect(x: 0, y: 0, width: max(frame.minX - 6, 0), height: 1), shape: .rounded(radius: 0, fill: .newLine, edge: nil)))
        drawing.lines.append(label)
        return drawing
    }

    static func newLineLabel(width: CGFloat) -> RowLine {
        RowLine(text: L10n.timelineNewLine(), frame: newLineLabelFrame(width: width), style: .marker)
    }

    /// Where the New line's label sits in its one-point row of `width`, centred on the line and overhanging the row
    /// upwards; the unread banner's cover leaves this place unpainted.
    static func newLineLabelFrame(width: CGFloat) -> NSRect {
        let font = RowLineStyle.marker.font
        let labelWidth = ceil(measure(L10n.timelineNewLine(), font: font)) + 1
        let labelHeight = ceil(font.ascender - font.descender)
        return NSRect(x: width - TimelineRowMetrics.trailingInset - labelWidth, y: 0.5 - labelHeight / 2, width: labelWidth, height: labelHeight + 2)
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

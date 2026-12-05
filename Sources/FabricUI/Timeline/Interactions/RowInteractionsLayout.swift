package import AppKit
package import FabricComponents
package import FabricPresentation
package import FabricCore
internal import FabricStrings
package import FabricSync

/// Where the interaction lines of a message row sit (DESIGN.md C49, C52, C53): the reply quote between the name row and
/// the body, and under the body the reaction pills, wrapping inside the text column, then the replies bar. The table's
/// row height and the row's layout both read these numbers, so a row never draws a line its height left out.
///
/// The Add Reaction pill's slot is always reserved at the end of the pills, so a row's height never changes when the
/// pointer enters it and the pill appears.
///
/// ```swift
/// let reactions = RowInteractionsLayout.reactions(header.reactions, textWidth: 640)
/// let extra = RowInteractionsLayout.footerHeight(of: header, reactions: reactions)
/// ```
nonisolated package enum RowInteractionsLayout {
    /// The emoji font at the current transcript scale.
    private static var reactionEmojiFont: NSFont { FabricFont.font(.reactionEmoji) }
    /// The count font at the current transcript scale.
    private static var reactionCountFont: NSFont { FabricFont.font(.reactionCountLabel) }
    /// The count font of a pill holding the account's own reaction.
    private static var ownReactionCountFont: NSFont { FabricFont.font(.ownReactionCountLabel) }
    /// Above the reaction line.
    package static let reactionsAbove = FabricMetric[.reactionsAbove]
    /// Under the reaction line: Slack's margin under its pills.
    package static let reactionsBelow = FabricMetric[.reactionsBelow]
    /// Above the replies bar.
    package static let repliesAbove = FabricMetric[.repliesAbove]
    /// The replies bar's height: Slack's 34 pt box, its faces 5 pt inside.
    package static let repliesHeight = MetricToken.repliesBar.numbers[0]
    /// A replier's avatar side in the replies bar.
    package static let replierSide = MetricToken.repliesBar.numbers[1]
    /// Above the "N replies" divider that stands for the replies bar under the root in its thread card (C54).
    package static let dividerAbove = FabricMetric[.threadDividerAbove]
    /// The height the divider adds; its count overhangs it.
    package static let dividerHeight = FabricMetric[.threadDivider]
    /// Between the root's hover fill and the divider band: Slack's root row ends above its separator's padding.
    package static let rootFillGap: CGFloat = 5.5
    /// Where the divider's rule stops before the row's trailing edge.
    package static let dividerTrailing = MetricToken.threadDivider.numbers[1]
    /// The reply quote's line height (a text quote).
    package static let quoteHeight: CGFloat = 18
    /// The space under the quote, before the body.
    package static let quoteBelow: CGFloat = 4

    /// The height the lines under the body take in `thread`'s timeline: the measured reactions, then a root's replies
    /// bar, or the "N replies" divider under the root in its own thread card.
    package static func footerHeight(of header: EventHeader, reactions: ReactionLayout?, in thread: ThreadSelection = .main) -> CGFloat {
        var height = reactions.map { reactionsAbove + $0.height + reactionsBelow } ?? 0
        if case .root = header.thread {
            height += dividesReplies(header, in: thread) ? dividerAbove + dividerHeight : repliesAbove + repliesHeight
        }
        return height
    }

    /// Whether `header`'s row is the root `thread` shows, whose replies bar is the "N replies" divider over its replies.
    package static func dividesReplies(_ header: EventHeader, in thread: ThreadSelection) -> Bool {
        thread == .thread(root: header.event)
    }

    /// The height the reply quote takes above the body: none for a row that is no rich reply, or whose original is the
    /// row directly above, where only the context shows (C52).
    package static func quoteHeight(of reply: ReplyMark) -> CGFloat {
        switch reply {
        case .none: 0
        case .to(let quote): quote.originalAbove ? 0 : quoteHeight + quoteBelow
        }
    }

    /// The arranged C49 capsules at the text column's width. An empty reaction list has no strip.
    package static func reactions(_ reactions: [ReactionItem], textWidth: CGFloat) -> ReactionLayout? {
        guard !reactions.isEmpty else {
            return nil
        }
        let metrics = ReactionLayoutMetrics(
            height: MetricToken.reactionPill.numbers[0], addWidth: MetricToken.reactionPill.numbers[2],
            gap: FabricMetric[.reactionGap], padding: FabricMetric[.reactionPadding], emojiSlot: MetricToken.reactionPill.numbers[3])
        let labels = reactions.map { ReactionLabel(emoji: $0.key, count: countText($0.count), own: $0.own != .none) }
        return ReactionLayout(
            labels: labels, width: textWidth, metrics: metrics, emojiFont: reactionEmojiFont, countFont: reactionCountFont,
            ownCountFont: ownReactionCountFont)
    }

    /// A pill's count as shown.
    package static func countText(_ count: Int64) -> String {
        String(count)
    }

    /// The replies bar's words after the count, as Slack's thread summary words them (`getThreadLatestReplyText`): a
    /// reply of today by its time, "Today at 9:46 AM" for the only reply and "Last reply today at 9:46 AM" for the latest
    /// of several; an earlier one by its age, bare for the only reply ("1 day ago", "12 days ago", "2 months ago", "1 year
    /// ago") and "Last reply 12 days ago" for the latest of several. While today or the reply's day is unknown, the day
    /// and time ("Last reply Oct 28 at 9:46 AM").
    package static func lastReplyText(_ summary: RepliesSummary, replies: ThreadReplyCount, today: TranscriptToday) -> String {
        guard case .known(let current) = today, let stamp = summary.stamp, let days = DayDividerLabel.days(from: stamp, to: current), days >= 0 else {
            return L10n.actionsLastReply(day: summary.day, time: summary.time)
        }
        let only = replies == .exact(1)
        if days == 0 {
            return only ? L10n.actionsOnlyReplyToday(time: summary.time) : L10n.actionsLastReplyToday(time: summary.time)
        }
        let age =
            switch days {
            case 1: L10n.actionsLastReplyDayAgo()
            case 2..<30: L10n.actionsLastReplyDaysAgo(count: days)
            case 30..<60: L10n.actionsLastReplyMonthAgo()
            case 60..<365: L10n.actionsLastReplyMonthsAgo(count: days / 30)
            case 365..<730: L10n.actionsLastReplyYearAgo()
            default: L10n.actionsLastReplyYearsAgo(count: days / 365)
            }
        return only ? age : L10n.actionsLastReplyAge(age: age)
    }

    /// The replies bar's count words: "1 reply", "4 replies", or "12+ replies" while the server knows of more replies
    /// than the account holds.
    package static func repliesText(_ replies: ThreadReplyCount) -> String {
        switch replies {
        case .exact(1): L10n.actionsRepliesOne()
        case .exact(let count): L10n.actionsReplies(count: Int(clamping: count))
        case .approximate(atLeast: let count): L10n.actionsRepliesAtLeast(count: Int(clamping: count))
        }
    }
}

/// What a row may do with reactions (DESIGN.md C49's two facts): add one, and take back its own, each allowed, denied, or
/// not known yet (which disables the paths, a temporary state).
nonisolated package struct ReactionGating: Sendable, Hashable {
    /// Adding a reaction.
    package let adding: ReactionPermission
    /// Taking back the account's own confirmed reaction.
    package let takingBack: ReactionPermission

    /// The gating from its facts.
    package init(adding: ReactionPermission, takingBack: ReactionPermission) {
        self.adding = adding
        self.takingBack = takingBack
    }

    /// The gating of a row in `context`: adding needs the account allowed to react (ES 1.4.7) and the power to send the
    /// type on the wire (`RoomCapabilities.send`, which reads `m.room.encrypted` in an encrypted room); taking back needs
    /// the power to redact its own events. With no room rules read, both are unknown.
    package static func of(_ context: TimelineRowContext) -> ReactionGating {
        guard context.capabilities.availability(of: .react, in: context.room.encryption) != .needsFullAccount else {
            return ReactionGating(adding: .denied, takingBack: permission(of: context, redact: true))
        }
        return ReactionGating(adding: permission(of: context, redact: false), takingBack: permission(of: context, redact: true))
    }

    /// One fact's permission in `context`.
    private static func permission(of context: TimelineRowContext, redact: Bool) -> ReactionPermission {
        guard case .read(let capabilities) = context.room else {
            return .unknown
        }
        let verdict: CapabilityVerdict
        if redact {
            verdict = capabilities.redact(.own)
        } else {
            guard let type = try? EventType("m.reaction") else {
                return .unknown
            }
            verdict = capabilities.send(type)
        }
        return switch verdict {
        case .allowed: .allowed
        case .denied: .denied
        case .unknown: .unknown
        }
    }

    /// Whether a pill of `reaction` is a button: the account's own while taking back is allowed (or its reaction is still
    /// sending, which can always be cancelled), another key while adding is allowed.
    package func pillIsButton(_ reaction: ReactionItem) -> Bool {
        switch reaction.own {
        case .sending: true
        case .reacted: takingBack == .allowed
        case .none: adding == .allowed
        }
    }
}

/// One reaction fact's answer.
nonisolated package enum ReactionPermission: Sendable, Hashable {
    /// The room's rules allow it.
    case allowed
    /// They refuse it.
    case denied
    /// They are not known yet.
    case unknown
}

/// Template symbols drawn in a colour inside a view's `draw`, where no image view holds them.
enum InteractionInk {
    /// `image` filled with `colour` where it is opaque.
    @MainActor
    static func tinted(_ image: NSImage, _ colour: NSColor) -> NSImage {
        NSImage(size: image.size, flipped: false) { @Sendable rect in
            image.draw(in: rect)
            colour.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }
}

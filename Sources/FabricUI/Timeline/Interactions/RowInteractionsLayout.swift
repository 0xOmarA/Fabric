package import AppKit
package import FabricPresentation
internal import FabricCore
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
/// let extra = RowInteractionsLayout.footerHeight(of: header, textWidth: 640)
/// let pills = RowInteractionsLayout.pillFrames(of: header.reactions, textWidth: 640)
/// ```
nonisolated package enum RowInteractionsLayout {
    /// A pill's height.
    package static let pillHeight = MetricToken.reactionPill.numbers[0]
    /// The Add Reaction pill's width.
    package static let addPillWidth = MetricToken.reactionPill.numbers[2]
    /// Between pills, across a line and between wrapped lines.
    package static let pillGap = FabricMetric[.reactionGap]
    /// Inside a pill, each side.
    package static let pillPadding = FabricMetric[.reactionPadding]
    /// From the emoji to the count inside a pill.
    package static let pillInnerGap: CGFloat = 4
    /// Above the reaction line.
    package static let reactionsAbove = FabricMetric[.reactionsAbove]
    /// Above the replies bar.
    package static let repliesAbove = FabricMetric[.repliesAbove]
    /// The replies bar's height.
    package static let repliesHeight = MetricToken.repliesBar.numbers[0]
    /// A replier's avatar side in the replies bar.
    package static let replierSide = MetricToken.repliesBar.numbers[1]
    /// The reply quote's line height (a text quote).
    package static let quoteHeight: CGFloat = 18
    /// The space under the quote, before the body.
    package static let quoteBelow: CGFloat = 4

    /// The height the lines under the body take: the reaction line (with its wraps) and the replies bar.
    package static func footerHeight(of header: EventHeader, textWidth: CGFloat) -> CGFloat {
        var height: CGFloat = 0
        if !header.reactions.isEmpty {
            height += reactionsAbove + reactionsHeight(of: header.reactions, textWidth: textWidth)
        }
        if case .root = header.thread {
            height += repliesAbove + repliesHeight
        }
        return height
    }

    /// The height the reply quote takes above the body: none for a row that is no rich reply, or whose original is the
    /// row directly above, where only the context shows (C52).
    package static func quoteHeight(of reply: ReplyMark) -> CGFloat {
        switch reply {
        case .none: 0
        case .to(let quote): quote.originalAbove ? 0 : quoteHeight + quoteBelow
        }
    }

    /// The reaction line's height for `reactions` in a column `textWidth` wide.
    package static func reactionsHeight(of reactions: [ReactionItem], textWidth: CGFloat) -> CGFloat {
        let frames = pillFrames(of: reactions, textWidth: textWidth)
        return (frames.map(\.maxY).max() ?? 0)
    }

    /// Each pill's frame from the line's top-leading corner, in the order the pills show, and last the Add Reaction
    /// pill's slot: a pill that does not fit after the one before it starts the next line.
    package static func pillFrames(of reactions: [ReactionItem], textWidth: CGFloat) -> [CGRect] {
        let widths = reactions.map(pillWidth) + [addPillWidth]
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        for width in widths {
            if x > 0, x + width > textWidth {
                x = 0
                y += pillHeight + pillGap
            }
            frames.append(CGRect(x: x, y: y, width: width, height: pillHeight))
            x += width + pillGap
        }
        return frames
    }

    /// A pill's width: the padding, the emoji, the inner gap and the count.
    package static func pillWidth(_ reaction: ReactionItem) -> CGFloat {
        let emoji = (reaction.key as NSString).size(withAttributes: [.font: FabricFont.font(.reactionEmoji)]).width
        let count = (countText(reaction.count) as NSString).size(withAttributes: [.font: FabricFont.font(.reactionCountLabel)]).width
        return ceil(pillPadding * 2 + emoji + pillInnerGap + count)
    }

    /// A pill's count as shown.
    package static func countText(_ count: Int64) -> String {
        String(count)
    }

    /// The replies bar's words after the count, Slack's (`threads/017`, `021`, `messages/065`): "Last reply today at
    /// 9:46 AM" for a reply of today, and the reply's age before that: "1 day ago", "12 days ago", "2 months ago", "1 year
    /// ago". While today or the reply's day is unknown, the day and time ("Last reply Oct 28 at 9:46 AM").
    package static func lastReplyText(_ summary: RepliesSummary, today: TranscriptToday) -> String {
        guard case .known(let current) = today, let stamp = summary.stamp, let days = DayDividerLabel.days(from: stamp, to: current), days >= 0 else {
            return L10n.actionsLastReply(day: summary.day, time: summary.time)
        }
        switch days {
        case 0: return L10n.actionsLastReplyToday(time: summary.time)
        case 1: return L10n.actionsLastReplyDayAgo()
        case 2..<30: return L10n.actionsLastReplyDaysAgo(count: days)
        case 30..<60: return L10n.actionsLastReplyMonthAgo()
        case 60..<365: return L10n.actionsLastReplyMonthsAgo(count: days / 30)
        case 365..<730: return L10n.actionsLastReplyYearAgo()
        default: return L10n.actionsLastReplyYearsAgo(count: days / 365)
        }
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
        NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            colour.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }
}

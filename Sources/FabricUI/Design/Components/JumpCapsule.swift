package import AppKit
package import FabricComponents
internal import FabricStrings
internal import FabricTextLayout

/// The floating jumps of the transcript, the labels of C62's jump pills (W14.5 places them).
nonisolated package enum FloatingJump: Sendable, Hashable {
    /// Go Up (`chevron.up`): unread messages are above the visible rect.
    case goUp
    /// "@" (`at`): an unseen mention of the user is above.
    case mention
    /// "12 New Messages" with `arrow.down`: the view is not at the live edge.
    case newMessages(count: Int)

    /// The words VoiceOver reads and the capsule shows.
    package var label: String {
        switch self {
        case .goUp: L10n.designGoUp()
        case .mention: L10n.designJumpToMention()
        case .newMessages(let count): count == 1 ? L10n.designNewMessageOne() : L10n.designNewMessagesCount(count: count)
        }
    }
}

/// Which of the transcript's jump pills a capsule is (DESIGN C62).
nonisolated package enum JumpPillKind: Sendable, Equatable {
    /// "12 New Messages" with `arrow.down`: messages arrived below a list scrolled away from the live end.
    case newBelow
    /// "3 new messages" with `arrow.up`: unread messages lie above the visible rows.
    case unreadAbove
    /// `at` and the count: highlighted messages the account has not seen lie above the visible rows.
    case mentionsAbove

    /// The capsule's symbol.
    var symbol: SymbolUse {
        switch self {
        case .newBelow: SymbolUse(.arrowDown, 12, .semibold)
        case .unreadAbove: SymbolUse(.arrowUp, 12, .semibold)
        case .mentionsAbove: SymbolUse(.at, 12, .semibold)
        }
    }

    /// The count is already visible. The tip explains where a press will take you.
    var destination: String {
        switch self {
        case .newBelow: L10n.menuJumpToLatest()
        case .unreadAbove: L10n.menuJumpToFirstUnread()
        case .mentionsAbove: L10n.designJumpToMention()
        }
    }

    /// The words the capsule shows for `count`.
    func words(_ count: Int) -> String {
        switch self {
        case .newBelow: FloatingJump.newMessages(count: count).label
        case .unreadAbove: count == 1 ? L10n.timelineUnreadAboveOne() : L10n.timelineUnreadAboveMany(count: count)
        case .mentionsAbove: String(count)
        }
    }

    /// The words VoiceOver reads for `count`.
    func label(_ count: Int) -> String {
        switch self {
        case .newBelow, .unreadAbove: words(count)
        case .mentionsAbove: count == 1 ? L10n.timelineMentionsAboveOne() : L10n.timelineMentionsAboveMany(count: count)
        }
    }
}

/// A transcript jump that supplies the shared glass capsule with its localized count and destination.
package final class NewMessagesCapsule: GlassJumpCapsule {
    /// The displayed count.
    package private(set) var count: Int
    /// The destination in the transcript.
    package let kind: JumpPillKind

    /// The capsule's height (2.5 `jumpPill`).
    package static var height: CGFloat { TranscriptOverlayMetrics.unreadHeight }
    /// The distance from the transcript header to the jump (2.3 `jumpPillTop`).
    package static var gapBelowHeader: CGFloat { 8 }
    /// The arrow (2.8: 12 pt semibold).
    package static let arrowSymbol = SymbolUse(.arrowDown, 12, .semibold)

    /// A jump with the localized text and artwork for `kind`.
    package init(count: Int, kind: JumpPillKind = .newBelow) {
        self.count = count
        self.kind = kind
        super.init(
            font: FabricFont.font(.jumpPill), height: Self.height,
            symbolPosition: kind == .mentionsAbove ? .leading : .trailing)
        update(count: count)
    }

    /// Capsules are built in code only.
    package required init?(coder: NSCoder) { nil }

    /// Shows the localized count and action.
    package func update(count: Int) {
        self.count = count
        let label = kind.label(count)
        show(
            text: kind.words(count), symbol: FabricSymbol.image(kind.symbol), spoken: label,
            toolTip: kind.destination,
            ink: FabricColor.color(.glassLabel))
    }
}

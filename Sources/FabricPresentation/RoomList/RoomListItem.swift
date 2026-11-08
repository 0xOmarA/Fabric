package import FabricCore
package import FabricStore
package import FabricSync

/// One row of the room list as the cell shows it (ES 1.8.4): built off the main actor from DC's list row and the
/// room's summary, so the cell only assigns values.
///
/// A degraded room keeps its last good summary with a repair marker and never leaves the list (C88); failed and
/// pending sends show in every filter (DC 10.6, R12).
nonisolated package struct RoomListItem: Sendable, Identifiable, Equatable {
    /// The room.
    package let id: RoomId
    /// Its section.
    package let section: ListSection
    /// Its title.
    package let title: RoomTitle
    /// Its avatar.
    package let avatar: RoomAvatar
    /// What the second line shows.
    package let preview: RoomPreview
    /// The badge.
    package let badge: RoomBadge
    /// Whether it is a direct chat.
    package let directness: Directness
    /// Its encryption as the list shows it.
    package let encryption: EncryptionDisplay
    /// Its outgoing state.
    package let sendQueue: SendQueueState
    /// Whether it is degraded (shown with a repair marker).
    package let health: SummaryHealth
}

/// A room's avatar.
nonisolated package enum RoomAvatar: Sendable, Hashable {
    /// The room's (or its only hero's) image, fetched through `MediaRepository` at the list's thumbnail size.
    case media(MxcUri)
    /// No image; the cell draws the title's initial.
    case none
}

/// What a room row's second line shows (DC 10.3).
nonisolated package enum RoomPreview: Sendable, Hashable {
    /// The latest message's plain projection, truncated by the summary projection.
    case text(UserText)
    /// The latest message cannot be decrypted yet.
    case undecryptable
    /// The latest message is from a device its owner has not cross-signed: "Alice sent a message from an unverified
    /// device", with the sender's name and never its content (owner decision 16, answer 5; CR-W7-22).
    case fromUnverifiedDevice(UserText)
    /// The latest message was redacted.
    case redacted
    /// The latest message is media without text.
    case media
    /// The user's own message that is still on its way or failed.
    case outgoing(TransactionId)
    /// Nothing to preview.
    case none
}

/// A room row's badge (ES 1.8.4: counts from DC; `atLeast` shows "n+").
nonisolated package enum RoomBadge: Sendable, Hashable {
    /// Nothing unread.
    case none
    /// Mentions and keywords: the most prominent badge.
    case highlight(BadgeCount)
    /// Messages that notify.
    case notify(BadgeCount)
    /// Unread messages that do not notify: a quiet dot.
    case quiet
    /// The user marked the room unread.
    case markedUnread
    /// The counts projection has not counted the room yet; nothing is claimed.
    case notCounted

    /// The badge of a list row's counts.
    package init(_ unread: RoomListUnread) {
        guard case .counted(let totals) = unread else {
            self = .notCounted
            return
        }
        let exact = totals.uncertainty.rawValue == 0
        let count = { (value: Int64) -> BadgeCount in
            let clamped = Int(clamping: value)
            return exact ? .exact(clamped) : .atLeast(clamped)
        }
        if totals.highlight > 0 {
            self = .highlight(count(totals.highlight))
        } else if totals.notify > 0 {
            self = .notify(count(totals.notify))
        } else if totals.unread > 0 {
            self = .quiet
        } else if totals.marked == .yes {
            self = .markedUnread
        } else {
            self = .none
        }
    }
}

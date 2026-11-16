package import FabricCore
package import FabricJSON

/// Per-room values the server computes and Fabric keeps as hints, never as truth (Law 17; DC 6.4
/// `RoomDelta.hints`, 10, 11.3).
package struct ServerRoomHints: Sendable, Equatable {
    /// `summary`.
    package let summary: RoomSummaryHints
    /// `unread_notifications`.
    package let unread: UnreadNotificationCounts
    /// `unread_thread_notifications`, per thread root.
    package let threadUnread: HintField<[ThreadNotificationCounts]>

    /// Hints from their parts.
    package init(summary: RoomSummaryHints, unread: UnreadNotificationCounts, threadUnread: HintField<[ThreadNotificationCounts]>) {
        self.summary = summary
        self.unread = unread
        self.threadUnread = threadUnread
    }

    /// Hints of a room section that carries none (invited, knocked and left rooms).
    package static let none = ServerRoomHints(summary: .none, unread: .none, threadUnread: .absent)
}

/// A joined room's `summary` (spec sync `RoomSummary`). Each field is sent only when it changed, so absence
/// means "unchanged or not reported", never zero.
package struct RoomSummaryHints: Sendable, Equatable {
    /// `m.heroes`.
    package let heroes: HintField<[UserId]>
    /// `m.joined_member_count`.
    package let joinedMemberCount: HintField<Int64>
    /// `m.invited_member_count`.
    package let invitedMemberCount: HintField<Int64>

    /// A summary that reports nothing.
    package static let none = RoomSummaryHints(heroes: .absent, joinedMemberCount: .absent, invitedMemberCount: .absent)

    /// A summary from its fields.
    package init(heroes: HintField<[UserId]>, joinedMemberCount: HintField<Int64>, invitedMemberCount: HintField<Int64>) {
        self.heroes = heroes
        self.joinedMemberCount = joinedMemberCount
        self.invitedMemberCount = invitedMemberCount
    }
}

/// The summary decodes field by field; only a non-object value fails.
extension RoomSummaryHints: JSONDecodable {
    /// Decodes a `summary` object.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard json.kind == .object else {
            throw JSONDecodingError(.typeMismatch(expected: .object, found: json.kind))
        }
        heroes = HintField.read("m.heroes", of: json)
        joinedMemberCount = HintField.readCount("m.joined_member_count", of: json)
        invitedMemberCount = HintField.readCount("m.invited_member_count", of: json)
    }
}

/// Server-computed notification counts of a room or thread (spec sync `unread_notifications`).
package struct UnreadNotificationCounts: Sendable, Equatable {
    /// `highlight_count`.
    package let highlightCount: HintField<Int64>
    /// `notification_count`.
    package let notificationCount: HintField<Int64>

    /// Counts that report nothing.
    package static let none = UnreadNotificationCounts(highlightCount: .absent, notificationCount: .absent)

    /// Counts from their fields.
    package init(highlightCount: HintField<Int64>, notificationCount: HintField<Int64>) {
        self.highlightCount = highlightCount
        self.notificationCount = notificationCount
    }
}

/// Counts decode field by field; only a non-object value fails.
extension UnreadNotificationCounts: JSONDecodable {
    /// Decodes an `unread_notifications` object.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard json.kind == .object else {
            throw JSONDecodingError(.typeMismatch(expected: .object, found: json.kind))
        }
        highlightCount = HintField.readCount("highlight_count", of: json)
        notificationCount = HintField.readCount("notification_count", of: json)
    }
}

/// The server's counts for one thread.
package struct ThreadNotificationCounts: Sendable, Equatable {
    /// The thread root.
    package let thread: EventId
    /// The thread's counts.
    package let counts: UnreadNotificationCounts

    /// The entries of an `unread_thread_notifications` object; a key that is not an event ID fails it.
    static func entries(of view: JSONView) throws(JSONDecodingError) -> [ThreadNotificationCounts] {
        var entries: [ThreadNotificationCounts] = []
        for member in try view.members() {
            do throws(JSONDecodingError) {
                guard let root = try? EventId(member.key.rawValue) else {
                    throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "sync.threadRoot")))
                }
                entries.append(ThreadNotificationCounts(thread: root, counts: try UnreadNotificationCounts(json: member.value)))
            } catch {
                throw error.prefixed(with: .key(member.key))
            }
        }
        return entries
    }
}

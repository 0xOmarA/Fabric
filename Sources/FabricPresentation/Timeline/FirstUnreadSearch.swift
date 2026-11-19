package import FabricCore
package import FabricStore
internal import FabricSync
internal import os

/// Go > Jump to First Unread (ES 1.8.8): the first unread event of the main timeline as the New line and the sidebar's
/// count find it (`UnreadStart`: the count's read position and the first event after it that the count counts, never
/// `m.fully_read`, the lead's decision for R10), so the jump lands on the message under the line, in one snapshot whatever
/// the number of unread messages.
///
/// ```swift
/// if case .event(let event) = await FirstUnreadSearch(user: me, readers: readers).firstUnread(in: room) { timeline.focus(on: event) }
/// ```
nonisolated package struct FirstUnreadSearch: Sendable {
    /// The account's own user.
    private let user: UserId
    /// The account's reader pool.
    private let readers: ReaderPool

    /// The search of `user`'s account through `readers`.
    package init(user: UserId, readers: ReaderPool) {
        self.user = user
        self.readers = readers
    }

    /// Go › Jump to First Unread: the event the New line sits above; none when nothing is unread.
    package func firstUnread(in room: RoomId) async -> FirstUnread {
        let user = user
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> FirstUnread in
                guard case .interned(let nid) = try snapshot.lookup(room),
                    let event = try UnreadStart.firstEvent(room: nid, roomId: room, account: user, in: snapshot)
                else {
                    return .none
                }
                return .event(event)
            }.value
        } catch {
            Log.ui.error("the first unread event could not be read: \(cases: error)")
            return .none
        }
    }
}

/// Where Jump to First Unread goes.
nonisolated package enum FirstUnread: Sendable, Equatable {
    /// This event.
    case event(EventId)
    /// Nothing is unread, or the timeline cannot be read.
    case none
}

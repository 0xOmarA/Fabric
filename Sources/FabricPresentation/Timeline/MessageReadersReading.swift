package import FabricCore
internal import FabricStore
package import FabricSync
internal import os

/// Who has read a message of one timeline (owner 2026-11-08: the Seen by row of the More actions menu; spec
/// `receipts.md`): other users' `m.read` receipts that reach the message (`MessageReaders`), each reader with their name
/// in the room, newest receipt first.
///
/// It reads once, when asked: the menu reads when it opens and does not follow receipts while it stays open, and the
/// rows never observe receipts, so receipt traffic never lays rows out again (ES PERF-15 `receiptChangesDoNotRelayoutRows`).
///
/// ```swift
/// let seenBy = MessageReadersReading(room: room, thread: .main, account: me, readers: surface.readers)
/// if case .readers(let readers) = await seenBy.readers(of: event) { menu.list(readers) }
/// ```
nonisolated package struct MessageReadersReading: Sendable {
    /// The room.
    let room: RoomId
    /// The timeline: the main one or a thread's.
    let thread: ThreadSelection
    /// The account's own user, who never counts.
    let account: UserId
    /// The store's readers.
    let readers: any SnapshotReading

    /// A reader of `room`'s `thread` for `account`, through `readers`.
    package init(room: RoomId, thread: ThreadSelection, account: UserId, readers: any SnapshotReading) {
        self.room = room
        self.thread = thread
        self.account = account
        self.readers = readers
    }

    /// Who has read `event` up to or past it, read in one snapshot off the main actor. In a thread's view a reply counts
    /// the thread's receipts and unthreaded ones, and the thread's root, a main-timeline event, counts the main
    /// timeline's (`receipts.md` threaded receipts); `.unknown` when the store cannot say.
    @concurrent package func readers(of event: EventId) async -> SeenBy {
        let room = room
        let thread = thread
        let account = account
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> SeenBy in
                guard case .interned(let nid) = try snapshot.lookup(room), case .interned(let reference) = try snapshot.lookup(event) else {
                    return .unknown
                }
                let scope: TimelineScope
                switch thread {
                case .thread(let root) where root != event:
                    guard case .interned(let rootReference) = try snapshot.lookup(root) else {
                        return .unknown
                    }
                    scope = .thread(root: rootReference.nid)
                case .thread, .main:
                    scope = .main
                }
                guard case .readers(let list) = try MessageReaders.read(event: reference.nid, room: nid, scope: scope, account: account, in: snapshot) else {
                    return .unknown
                }
                return .readers(
                    try list.map { reader throws(StoreFailure) in
                        NamedReader(
                            reader: reader, name: try RoomSummaryRead.memberName(of: reader.user, in: room, snapshot: snapshot),
                            avatar: try RoomSummaryRead.memberAvatar(of: reader.user, in: room, snapshot: snapshot))
                    })
            }.value
        } catch {
            Log.ui.error("the readers of a message could not be read: \(String(describing: error), privacy: .public)")
            return .unknown
        }
    }
}

/// Who has read a message, as its Seen by row lists them.
nonisolated package enum SeenBy: Sendable, Equatable {
    /// The store cannot say: the message is not in the room's live sequence, or the read failed. The row is left out.
    case unknown
    /// The readers, newest receipt first; empty when nobody has read it yet ("Not seen yet").
    case readers([NamedReader])

    /// The readers other than `user`: the message's sender, who has seen what they wrote, never counts as having seen it.
    package func excluding(_ user: UserId) -> SeenBy {
        switch self {
        case .unknown: .unknown
        case .readers(let readers): .readers(readers.filter { $0.reader.user != user })
        }
    }
}

/// One reader with their name in the room.
nonisolated package struct NamedReader: Sendable, Equatable {
    /// The reader and their receipt time.
    package let reader: MessageReader
    /// Their disambiguated name, when the summary projection named them.
    package let name: MemberNameLookup
    /// Their picture in the room, which their row of the Seen by list shows once decoded (C28).
    package let avatar: MxcUri?

    /// A reader with their name and picture.
    package init(reader: MessageReader, name: MemberNameLookup, avatar: MxcUri? = nil) {
        self.reader = reader
        self.name = name
        self.avatar = avatar
    }
}

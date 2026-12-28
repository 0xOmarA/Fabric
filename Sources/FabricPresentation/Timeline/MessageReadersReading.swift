package import FabricCore
package import FabricStore
package import FabricSync
internal import Foundation
internal import os

/// Who has read a message of one timeline (owner 2026-11-08: the Seen by row of the More actions menu; spec
/// `receipts.md`): other users' `m.read` receipts that reach the message (`MessageReaders`), each reader with their name
/// in the room, newest receipt first.
///
/// It reads when asked. A receipt badge or reader sheet can ask again as receipts move, without laying out the
/// message rows again (ES PERF-15 `receiptChangesDoNotRelayoutRows`).
///
/// ```swift
/// let seenBy = MessageReadersReading(room: room, thread: .main, account: me, readers: surface.readers)
/// if case .readers(let readers) = await seenBy.readers(of: event) { menu.list(readers) }
/// ```
nonisolated package struct MessageReadersReading: Sendable {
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
    /// timeline's (`receipts.md` threaded receipts). An uncovered event is unknown; a failed read is unavailable.
    @concurrent package func readers(of event: EventId) async -> SeenBy {
        switch await readOrder(of: event, excluding: nil) {
        case .success(.some(let order)):
            guard let names = await named(order) else { return .unavailable }
            return .readers(names)
        case .success(nil):
            return .unknown
        case .failure:
            return .unavailable
        }
    }

    /// Who has read `event` up to or past it, without `sender`, newest receipt first, unnamed: the order the Seen by
    /// sheet takes once when it opens and pages through, so a receipt that arrives meanwhile neither lists a person
    /// twice nor skips one. Nil when the store cannot say. Reading sends nothing.
    @concurrent package func order(of event: EventId, excluding sender: UserId?) async -> [MessageReader]? {
        try? await readOrder(of: event, excluding: sender).get()
    }

    /// Keeps an uncovered event distinct from a failed snapshot for the message menu.
    @concurrent private func readOrder(of event: EventId, excluding sender: UserId?) async -> Result<[MessageReader]?, StoreFailure> {
        let room = room
        let thread = thread
        let account = account
        do {
            let ordered = try await readers.read { snapshot throws(StoreFailure) -> [MessageReader]? in
                guard case .interned(let nid) = try snapshot.lookup(room), case .interned(let reference) = try snapshot.lookup(event) else {
                    return nil
                }
                let scope: TimelineScope
                switch thread {
                case .thread(let root) where root != event:
                    guard case .interned(let rootReference) = try snapshot.lookup(root) else {
                        return nil
                    }
                    scope = .thread(root: rootReference.nid)
                case .thread, .main:
                    scope = .main
                }
                guard case .readers(let all) = try MessageReaders.read(event: reference.nid, room: nid, scope: scope, account: account, in: snapshot) else {
                    return nil
                }
                return all.filter { $0.user != sender }
            }.value
            return .success(ordered)
        } catch {
            Log.ui.error("the readers of a message could not be read: \(cases: error)")
            return .failure(error)
        }
    }

    /// `readers`, each with their name and picture in the room, in their order; nil when the store cannot be read.
    @concurrent package func named(_ readers: [MessageReader]) async -> [NamedReader]? {
        let room = room
        do {
            let result = try await self.readers.read { snapshot throws(StoreFailure) in
                var handles: [UserId: String] = [:]
                let named = try readers.map { reader throws(StoreFailure) in
                    let label = try RoomSummaryRead.memberLabel(of: reader.user, in: room, snapshot: snapshot)
                    if label.showsUserID { handles[reader.user] = reader.user.rawValue }
                    return NamedReader(reader: reader, name: label.name,
                                       avatar: try RoomSummaryRead.memberAvatar(of: reader.user, in: room, snapshot: snapshot))
                }
                return (named, handles)
            }.value
            var named = result.0
            let identities = RoomListItem.addressLabels(result.1, own: account)
            for index in named.indices { named[index].identity = identities[named[index].reader.user] }
            return NamedReader.seenByOrder(named)
        } catch {
            Log.ui.error("the names of a message's readers could not be read: \(cases: error)")
            return nil
        }
    }
}

/// Someone's read position moving in one room, which an open Seen by sheet follows (owner R4, 2026-11-18: a reader
/// who arrives while the sheet is open is said at once, on its first page too): a wakeup per batch of commits, and
/// whether one of them moved a read position in the room. An open sheet or a mounted message receipt can subscribe
/// without laying out the message rows (ES PERF-15).
///
/// ```swift
/// let changes = model.receiptChanges()
/// for await _ in changes.wakeups where changes.moved() { await lookForNewReaders() }
/// ```
nonisolated package final class RoomReceiptChanges: Sendable {
    private let room: RoomId
    /// The feed subscription, which leaves the feed when this goes.
    private let subscription: ChangeSubscription

    /// The read positions of `room`, woken by `feed` from now on.
    package init(room: RoomId, feed: ChangeFeed) {
        self.room = room
        subscription = feed.subscribe([.othersReceipts, .receipts])
    }

    /// At most one buffered wakeup for the commits since the last `moved()`.
    package var wakeups: TrackedStream<Void> {
        subscription.wakeups
    }

    /// Whether a commit since the last call moved a read position in the room; takes those commits.
    package func moved() -> Bool {
        let room = room
        return subscription.drain().contains { record in
            [InputKind.othersReceipts, .receipts].contains { kind in
                record.changes.touches([kind], in: room)
            }
        }
    }
}

/// Who has read a message, as its Seen by row lists them.
nonisolated package enum SeenBy: Sendable, Equatable {
    /// The store has no comparable read position because the event is outside the live sequence.
    case unknown
    /// The read started but the store could not return the readers or their names.
    case unavailable
    /// The readers, newest receipt first; empty when nobody has read it yet ("Not seen yet").
    case readers([NamedReader])

    /// The readers other than `user`: the message's sender, who has seen what they wrote, never counts as having seen it.
    package func excluding(_ user: UserId) -> SeenBy {
        switch self {
        case .unknown: .unknown
        case .unavailable: .unavailable
        case .readers(let readers): .readers(readers.filter { $0.reader.user != user })
        }
    }
}

/// One reader with their name in the room.
nonisolated package struct NamedReader: Sendable, Equatable {
    /// The reader and their receipt time.
    package let reader: MessageReader
    /// Their name, when the summary projection named them.
    package let name: MemberNameLookup
    /// The handle that also distinguishes this reader on the conversation's sender lines.
    package fileprivate(set) var identity: RoomListItem.AddressLabel?
    /// Their picture in the room, which their row of the Seen by list shows once decoded (C28).
    package let avatar: MxcUri?

    /// `readers` in the Seen by list's order: the newest read first by the minute the list shows, people who read in the
    /// same minute in name order (by user ID where the room names nobody), and readers whose receipt carried no time
    /// last, in name order (the owner's report of 2026-11-23: 25, 21, 22, 23, 24, 18 for one minute).
    package static func seenByOrder(_ readers: [NamedReader]) -> [NamedReader] {
        readers.sorted(by: seenByComesFirst)
    }

    /// Whether `left` comes before `right` in Seen By: the later read minute first, then name order.
    private static func seenByComesFirst(_ left: NamedReader, _ right: NamedReader) -> Bool {
        let leftMinute = readMinute(of: left)
        let rightMinute = readMinute(of: right)
        if leftMinute != rightMinute {
            return leftMinute > rightMinute
        }
        let order = sortName(of: left).localizedStandardCompare(sortName(of: right))
        if order == .orderedSame { return left.reader.user.rawValue < right.reader.user.rawValue }
        return order == .orderedAscending
    }

    /// The minute a reader read at, or the smallest value when the server gave no time.
    private static func readMinute(of reader: NamedReader) -> Int64 {
        guard let readAt = reader.reader.readAt else {
            return Int64.min
        }
        return readAt.milliseconds / 60_000
    }

    /// The name a reader is sorted by: the shown name, else the user id.
    private static func sortName(of reader: NamedReader) -> String {
        switch reader.name {
        case .named(let shown):
            return shown.revealForDisplay()
        case .notNamed:
            return reader.reader.user.rawValue
        }
    }

    /// A reader with their name and picture.
    package init(reader: MessageReader, name: MemberNameLookup, avatar: MxcUri? = nil) {
        self.reader = reader
        self.name = name
        self.avatar = avatar
    }
}

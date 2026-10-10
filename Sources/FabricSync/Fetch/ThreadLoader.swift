package import FabricAPI
package import FabricCore
internal import FabricProtocol
package import FabricStore

/// Thread history outside the stream (DC 8.5): fills of thread gaps through `/relations`, and the thread list
/// through `/threads`.
///
/// A thread gap (`thread_gap`) holds the newer side as `from_token` (a sync `next_batch` or a relations
/// `next_batch`) and the older side as `to_token` when known; sync tokens are valid `from` and `to` of
/// `/relations` (relations.yaml). A fill asks `GET /rooms/{roomId}/relations/{root}/m.thread?dir=b` with them,
/// stores the replies unplaced in the room (the room's own order places them when its pagination reaches them),
/// and places them in the thread's order right before the gap's newer side, oldest first. The gap closes when
/// the page reaches a reply already placed on its older side, or when `next_batch` is absent (the bound or the
/// thread's first reply was reached); otherwise it takes `next_batch` as its newer side. The commit checks that
/// the gap still has the tokens the request used (Law 19).
///
/// The thread list stores each root and the relating events bundled in it (the latest reply), which feed
/// `thread_summary` through the relations index; its order is the summaries' activity, never timestamps.
///
/// The lease's `PaginationController` holds the loader and runs both for views: an open thread view's
/// `PaginationDemand.threadGap` and the thread list's `PaginationDemand.threadList` (DC 7.4, 8.5).
///
/// ```swift
/// let filled = try await threads.fill(gap, trace: .random())
/// let page = try await threads.threadList(of: room, from: nil, trace: .random())
/// ```
package struct ThreadLoader: Sendable {
    /// The coordinator.
    private let sender: any RequestSender
    /// The account the requests are sent for.
    private let scope: RequestScope
    /// The store's readers.
    private let readers: ReaderPool
    /// The writer of thread pages.
    private let writer: FencedWriter
    /// The follow-up writes of stored events.
    private let settlement: FetchedEventSettlement
    /// The process's clocks: every commit's `now` is their continuous reading (backbone 3.7).
    private let time: TimeSource

    /// A loader for `account`'s store, committing on `time`'s continuous clock.
    package init(
        sender: any RequestSender, account: AccountKey, readers: ReaderPool, writer: FencedWriter, settlement: FetchedEventSettlement, time: TimeSource
    ) {
        self.sender = sender
        scope = .account(account)
        self.readers = readers
        self.writer = writer
        self.settlement = settlement
        self.time = time
    }

    /// Fills one page of a thread gap.
    package func fill(_ gap: ThreadGapID, trace: TraceID) async throws(ThreadFillFailure) -> ThreadFill {
        let target: ThreadGapTarget
        do {
            guard let read = try await readers.read({ snapshot throws(StoreFailure) in try ThreadGapTarget.read(gap, in: snapshot) }).value else {
                return .gapGone
            }
            target = read
        } catch {
            throw .store(error)
        }
        let received: Received<GetRelatingEventsWithRelTypeResponse>
        do {
            received = try await sender.read(
                GetRelatingEventsWithRelType(
                    roomId: target.room, eventId: target.root, relType: "m.thread", from: target.from, to: target.to, limit: Self.pageSize,
                    dir: .b), scope: scope, options: ReadOptions(base: SendOptions(priority: .visible, trace: trace)))
        } catch {
            throw .network(error)
        }
        let settlement = self.settlement
        let context = CommitContext(attention: .none, now: time.continuousNow, receivedAt: received.receivedAt)
        do {
            return try await writer.write(.pagination(trace, .visibleGap(target.room)), context: context) { txn throws(StoreFailure) in
                guard let current = try ThreadGapTarget.read(gap, in: txn), current.from == target.from, current.to == target.to else {
                    return .discardedStale
                }
                let sorted = ReceivedRoomEvents(received.value.chunk, room: target.room, wireOrder: .newestFirst, arrival: .pagination)
                try settlement.storeUnplaced(sorted, members: [], in: &txn)
                return try ThreadPlacement.place(sorted, into: current, next: received.value.nextBatch, in: &txn)
            }.value
        } catch {
            throw .store(error)
        }
    }

    /// One page of the room's thread list: the roots, stored with the events bundled in them.
    package func threadList(of room: RoomId, from token: PaginationToken?, trace: TraceID) async throws(ThreadFillFailure) -> ThreadListPage {
        let received: Received<GetThreadRootsResponse>
        do {
            received = try await sender.read(
                GetThreadRoots(roomId: room, include: .all, limit: Self.pageSize, from: token), scope: scope,
                options: ReadOptions(base: SendOptions(priority: .visible, trace: trace)))
        } catch {
            throw .network(error)
        }
        let sorted = ReceivedRoomEvents(received.value.chunk, room: room, wireOrder: .oldestFirst, arrival: .fetchedById)
        let settlement = self.settlement
        let context = CommitContext(attention: .none, now: time.continuousNow, receivedAt: received.receivedAt)
        do {
            _ = try await writer.write(.pagination(trace, .visibleGap(room)), context: context) { txn throws(StoreFailure) in
                try settlement.storeUnplaced(sorted, members: [], in: &txn)
            }
        } catch {
            throw .store(error)
        }
        return ThreadListPage(roots: sorted.ids, next: received.value.nextBatch.flatMap { try? PaginationToken($0) })
    }

    /// The `limit` of a thread page.
    private static let pageSize: Int64 = 50
}

/// A `thread_gap` row's ID.
package struct ThreadGapID: Sendable, Hashable, CustomStringConvertible {
    /// The rowid.
    package let value: Int64

    /// Validates a positive rowid.
    package init(_ value: Int64) throws(TimelineRowIDError) {
        guard value > 0 else {
            throw .notPositive(value)
        }
        self.value = value
    }

    /// `thread-gap#<id>`.
    package var description: String { "thread-gap#\(value)" }
}

/// What one thread fill did.
package enum ThreadFill: Sendable, Equatable {
    /// Replies were placed; the gap closed or moved its newer side.
    case placed(replies: Int, gap: ThreadGapAfterFill)
    /// The gap no longer exists.
    case gapGone
    /// The gap's tokens changed while the request ran: nothing was written.
    case discardedStale
    /// The page placed nothing and its `next_batch` is the gap's own newer side: the gap is unchanged, and asking
    /// again at once would get the same page (DC 7.4 "Progress required").
    case noProgress
}

/// A thread gap after a fill.
package enum ThreadGapAfterFill: Sendable, Equatable {
    /// Closed.
    case closed
    /// Open, with its newer side moved to the page's `next_batch`.
    case open
}

/// One page of a thread list.
package struct ThreadListPage: Sendable, Equatable {
    /// The roots, in the server's order.
    package let roots: [EventId]
    /// The token of the next page, when there is one.
    package let next: PaginationToken?

    /// A page of `roots`, followed by the page `next` names when there is one.
    package init(roots: [EventId], next: PaginationToken?) {
        self.roots = roots
        self.next = next
    }
}

/// Why a thread request failed.
package enum ThreadFillFailure: Error, Sendable, Equatable {
    /// The request failed.
    case network(NetworkFailure)
    /// The store could not be read or written.
    case store(StoreFailure)
}

package import FabricAPI
package import FabricCore
internal import FabricProtocol
package import FabricStore

/// Thread history outside the stream (DC 8.5): fills of thread gaps through `/relations`, and the thread list
/// through `/threads`.
///
/// A thread gap (`thread_gap`) holds the newer side as `from_token` (a sync `next_batch` or a relations
/// `next_batch`) and the older side as `to_token` when known; sync tokens are valid `from` and `to` of
/// `/relations` (relations.yaml). A fill asks `GET /rooms/{roomId}/relations/{root}?dir=b&recurse=true` with them,
/// without `rel_type`: `m.thread` would filter out the relations to the thread's replies (`_index.md`, "Relationships
/// between events"), so the reactions, edits and redactions of back-filled replies come with them. Every returned event
/// is stored unplaced in the room (the room's own order places them when its pagination reaches them; a relation
/// inherits its target's thread and feeds the relations index), and the page's own replies, the events whose
/// cleartext `m.relates_to` is `m.thread` to the root, are placed in the thread's order right before the gap's newer
/// side, oldest first. A server before v1.10 ignores `recurse` and still returns the direct replies. The gap closes when
/// the page reaches a reply already placed on its older side, or when `next_batch` is absent (the bound or the
/// thread's first reply was reached); otherwise it takes `next_batch` as its newer side, and a page of relations alone
/// with a new `next_batch` is progress. The commit checks that the gap still has the tokens the request used (Law 19).
///
/// A thread the store has no order of is seeded by background history or on first open, with one gap from the
/// stored sync position. A fill first tries to place replies from the room's stored timeline.
///
/// The thread list stores each root and the relating events bundled in it (the latest reply), which feed
/// `thread_summary` through the relations index; its order is the summaries' activity, never timestamps.
///
/// The lease's `PaginationController` holds a loader for open thread views' `PaginationDemand.threadGap` (DC 7.4);
/// the threads panel asks its own lease-scoped loader for the thread list (`AccountRuntime.threadLoader`).
///
/// A guest's loader (`ThreadRoute.roomMessages`, DC 9.10) sends neither `/relations` nor `/threads`, which
/// `guest_access.md` does not list: it closes a gap from `main`'s stored rows when `main` holds the span, and otherwise
/// fills it through `/messages` (`ThreadLoader+Guest.swift`); its thread list is the threads the store holds.
///
/// ```swift
/// let filled = try await threads.fill(gap, trace: .random())
/// let page = try await threads.threadList(of: room, from: nil, trace: .random())
/// ```
package struct ThreadLoader: Sendable {
    /// The coordinator.
    let sender: any RequestSender
    /// The account the requests are sent for.
    let scope: RequestScope
    /// The store's readers.
    let readers: ReaderPool
    /// The writer of thread pages.
    let writer: FencedWriter
    /// The follow-up writes of stored events.
    let settlement: FetchedEventSettlement
    /// The process's clocks: every commit's `now` is their continuous reading (backbone 3.7).
    let time: TimeSource
    /// How gaps are filled and the list is read.
    private let route: ThreadRoute

    /// A full account's loader for `account`'s store, committing on `time`'s continuous clock.
    package init(
        sender: any RequestSender, account: AccountKey, readers: ReaderPool, writer: FencedWriter, settlement: FetchedEventSettlement, time: TimeSource
    ) {
        self.init(sender: sender, account: account, readers: readers, writer: writer, settlement: settlement, time: time, route: .relations)
    }

    /// A loader for `account`'s store that fills and lists as `route` says, committing on `time`'s continuous clock.
    package init(
        sender: any RequestSender, account: AccountKey, readers: ReaderPool, writer: FencedWriter, settlement: FetchedEventSettlement, time: TimeSource,
        route: ThreadRoute
    ) {
        self.sender = sender
        scope = .account(account)
        self.readers = readers
        self.writer = writer
        self.settlement = settlement
        self.time = time
        self.route = route
    }

    /// Fills one page of a thread gap.
    package func fill(_ gap: ThreadGapID, trace: TraceID, background: Bool = false) async throws(ThreadFillFailure) -> ThreadFill {
        if let local = try await fillFromLocalHistory(gap, trace: trace, background: background) {
            return local
        }
        switch route {
        case .relations: return try await fillThroughRelations(gap, trace: trace, background: background)
        case .roomMessages: return try await fillThroughRoomMessages(gap, trace: trace, background: background)
        }
    }

    /// Fills one page of a thread gap through `/relations`.
    private func fillThroughRelations(_ gap: ThreadGapID, trace: TraceID, background: Bool) async throws(ThreadFillFailure) -> ThreadFill {
        let target: ThreadGapTarget
        do {
            guard let read = try await readers.read({ snapshot throws(StoreFailure) in try ThreadGapTarget.read(gap, in: snapshot) }).value else {
                return .gapGone
            }
            target = read
        } catch {
            throw .store(error)
        }
        let received: Received<GetRelatingEventsResponse>
        do {
            received = try await sender.read(
                GetRelatingEvents(
                    roomId: target.room, eventId: target.root, from: target.from, to: target.to,
                    limit: background ? Self.backgroundPageSize : Self.pageSize, dir: .b, recurse: true),
                scope: scope, options: ReadOptions(base: SendOptions(priority: background ? .maintenance : .visible, trace: trace)))
        } catch {
            throw .network(error)
        }
        let settlement = self.settlement
        let context = CommitContext(attention: .none, now: time.continuousNow, receivedAt: received.receivedAt)
        do {
            if background { await writer.urgency.yield() }
            return try await writer.write(.pagination(trace, background ? .searchBackfill : .visibleGap(target.room)), context: context) { txn throws(StoreFailure) in
                guard let current = try ThreadGapTarget.read(gap, in: txn), current.from == target.from, current.to == target.to else {
                    return .discardedStale
                }
                let sorted = ReceivedRoomEvents(received.value.chunk, room: target.room, wireOrder: .newestFirst, arrival: .pagination)
                try settlement.storeUnplaced(sorted, members: [], in: &txn)
                return try ThreadPlacement.place(Self.replies(in: sorted, to: target.root), into: current, next: received.value.nextBatch, in: &txn)
            }.value
        } catch {
            throw .store(error)
        }
    }

    /// Seeds the order of the thread of `root` when the store holds none (DC 8.5 "First open"), in one fenced commit.
    package func seed(_ root: EventId, in room: RoomId, trace: TraceID) async throws(StoreFailure) -> ThreadSeed {
        let now = time.continuousNow
        return try await writer.write(.pagination(trace, .visibleGap(room)), context: CommitContext(attention: .none, now: now, receivedAt: now)) {
            txn throws(StoreFailure) in
            guard case .interned(let roomNid) = try txn.lookup(room) else {
                return .notStreaming
            }
            return try ThreadOrder.seed(root: try txn.intern(root, receivedIn: roomNid).nid, room: room, in: &txn)
        }.value
    }

    /// Prepares the next gap for background history without depending on a thread view being opened.
    func prepareHistory(_ work: ThreadHistoryWork, trace: TraceID) async throws(StoreFailure) -> ThreadSeed {
        await writer.urgency.yield()
        let now = time.continuousNow
        return try await writer.write(.pagination(trace, .searchBackfill), context: CommitContext(attention: .none, now: now, receivedAt: now)) {
            txn throws(StoreFailure) in
            try ThreadOrder.prepareHistory(work.root, in: work.room, in: &txn)
        }.value
    }

    /// The IDs of the events of `sorted` that are replies in the thread of `root` (their cleartext `m.relates_to` is
    /// `m.thread` to it), oldest first; the page's other events are relations to replies or to the root.
    static func replies(in sorted: ReceivedRoomEvents, to root: EventId) -> [EventId] {
        sorted.envelopes.compactMap { event -> EventId? in
            guard case .present(let relation) = RelatesTo.read(from: event.content), case .thread(let target, _)? = relation.relation, target == root else {
                return nil
            }
            return event.eventId
        }
    }

    /// One page of the room's thread list: the roots, stored with the events bundled in them. A guest's list sends no
    /// request and adds nothing: the threads panel shows the threads the store holds (DC 9.10).
    package func threadList(of room: RoomId, from token: PaginationToken?, trace: TraceID) async throws(ThreadFillFailure) -> ThreadListPage {
        guard case .relations = route else {
            return ThreadListPage(roots: [], next: nil)
        }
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
    private static let backgroundPageSize: Int64 = 100
}

/// How a loader fills thread gaps and reads the thread list (DC 8.5, 9.10).
package enum ThreadRoute: Sendable, Equatable {
    /// `/relations` and `/threads`: a full account.
    case relations
    /// `main`'s stored rows or `/messages`, and the stored threads only: a guest.
    case roomMessages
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
    /// The gap was closed from the room's stored rows, with no request.
    case closedFromStoredRows(replies: Int)
    /// The first page was placed from the room's stored rows. Older replies are still to be placed.
    case continuedFromStoredRows(replies: Int)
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

    /// A page of `roots` followed by the page at `next`.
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

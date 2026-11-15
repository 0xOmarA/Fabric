import FabricCore
import FabricProtocol
import FabricStore
import FabricSync

/// The server's timeline of one room as the test scripts it: events `0..<head` in server order, event 0 being
/// the room's `m.room.create`, and token `t<i>` denoting the position just before event `i`. Every response
/// it builds is what a spec-following server returns for that position, optionally with a scripted fault.
struct ServerRoom {
    /// The room.
    let room: RoomId
    /// A prefix that keeps event IDs unique across the rooms of one store.
    let tag: String
    /// The number of events the server holds.
    var head: Int
    /// The events `ServerRoom.other` sent; every other event is `ServerRoom.peer`'s.
    var otherSender: Set<Int> = []

    /// The sender of most events.
    static let peer = try! UserId("@peer:server.example")
    /// The sender of the events in `otherSender`.
    static let other = try! UserId("@other:server.example")

    /// A room with `head` events.
    init(tag: String, head: Int) throws {
        room = try RoomId("!\(tag):server.example")
        self.tag = tag
        self.head = head
    }

    /// The event ID of event `index`.
    func eventID(_ index: Int) throws -> EventId {
        try EventId("$\(tag)e\(index)")
    }

    /// Event `index` as a batch carries it.
    func event(_ index: Int) throws -> BatchEvent {
        let category: EventCategory = index == 0 ? .state(StateKey("")) : .message
        let type = try EventType(index == 0 ? "m.room.create" : "m.room.message")
        return BatchEvent(
            id: try eventID(index), sender: otherSender.contains(index) ? Self.other : Self.peer, type: type, category: category,
            originTimestamp: ServerInstant(milliseconds: 1_700_000_000_000 + Int64(index)), decode: .valid,
            raw: Array("{\"event_id\":\"$\(tag)e\(index)\"}".utf8))
    }

    /// Token `t<index>`.
    static func token(_ index: Int) throws -> PaginationToken {
        try PaginationToken("t\(index)")
    }

    /// The position a token names, or `nil` for text that is not a `t<i>` token.
    static func position(of token: String) -> Int? {
        guard token.hasPrefix("t") else {
            return nil
        }
        return Int(token.dropFirst())
    }

    /// The sync response for a request from `since` (absent for the first request) with timeline limit
    /// `limit`: the newest `limit` events since then, `limited` when more exist, `prev_batch` before the first
    /// delivered event. `fault` rewrites the flag the way a proxy can (C21).
    func sync(since: Int?, limit: Int, epoch: Int64, fault: LimitedFault = .none, arrival: Arrival = .liveSync) throws -> SyncResponse {
        let start = since ?? 0
        let first = max(start, head - limit)
        let flag: LimitedFlag =
            switch (first > start, fault) {
            case (true, .none): .limited
            case (true, .rewrittenFalse), (false, .rewrittenFalse): .notLimited
            case (true, .stripped), (false, .stripped): .absent
            case (false, .none): .notLimited
            }
        let edges = SyncTimelineEdges(
            limited: flag, prevBatch: try Self.token(first), requestedLimit: try TimelineLimit(limit),
            since: try since.map { try SyncToken("t\($0)") }, epoch: epoch)
        let batch = try ServerOrderedBatch(
            room: room, events: try (first..<head).map { try event($0) }, arrival: arrival, edges: .sync(edges))
        return SyncResponse(batch: batch, edges: edges, indexes: Array(first..<head), nextBatch: head)
    }

    /// A `/messages?dir=b` page from position `from`, bounded by `to` when given: up to `size` events older
    /// than `from`, newest first on the wire and oldest first here; `end` is absent when the bound or the
    /// room's start was reached. `overlap` re-includes that many events at and after `from` (C45).
    /// `endWithCreation` gives the page that holds the room's `m.room.create` an `end` all the same, as tuwunel and
    /// Synapse do: they say the history ended only with the next, empty page.
    func backwardPage(from: Int, to: Int?, size: Int, overlap: Int = 0, endWithCreation: Bool = false) throws -> PageResponse {
        let floor = to ?? 0
        let oldest = max(floor, from - size)
        let newestIncluded = min(head, from + overlap)
        let indexes = Array(oldest..<newestIncluded)
        let end: PaginationToken? = oldest > floor || (endWithCreation && oldest == 0 && !indexes.isEmpty) ? try Self.token(oldest) : nil
        return PageResponse(
            batch: try ServerOrderedBatch(room: room, events: try indexes.map { try event($0) }, arrival: .pagination, edges: .page),
            evidence: .paginationResponse(end: end, bound: to == nil ? .unbounded : .toBounded), indexes: indexes)
    }

    /// A `/messages?dir=f` page from position `from`, bounded by `to` when given: up to `size` events from
    /// `from` on; `end` is absent when the bound or the newest event was reached.
    func forwardPage(from: Int, to: Int?, size: Int) throws -> PageResponse {
        let ceiling = min(to ?? head, head)
        let newest = min(ceiling, from + size)
        let indexes = from < newest ? Array(from..<newest) : []
        let end: PaginationToken? = newest < ceiling ? try Self.token(newest) : nil
        return PageResponse(
            batch: try ServerOrderedBatch(room: room, events: try indexes.map { try event($0) }, arrival: .pagination, edges: .page),
            evidence: .paginationResponse(end: end, bound: to == nil ? .unbounded : .toBounded), indexes: indexes)
    }

    /// A `/context` response around event `focus`: `before` events before it and `after` after it, `start`
    /// absent at the room's start, `end` after the newest returned event.
    func context(around focus: Int, before: Int, after: Int) throws -> ContextResponse {
        let oldest = max(0, focus - before)
        let newest = min(head - 1, focus + after)
        let indexes = Array(oldest...newest)
        let edges = ContextEdges(start: oldest > 0 ? try Self.token(oldest) : nil, end: try Self.token(newest + 1))
        return ContextResponse(
            batch: try ServerOrderedBatch(room: room, events: try indexes.map { try event($0) }, arrival: .context, edges: .context(edges)),
            focus: try eventID(focus), indexes: indexes, edges: edges)
    }
}

/// How a scripted proxy rewrites `limited`.
enum LimitedFault: CaseIterable {
    /// Untouched.
    case none
    /// `limited: true` rewritten to `false`.
    case rewrittenFalse
    /// The field removed.
    case stripped
}

/// A sync response for one room.
struct SyncResponse: Sendable {
    /// The batch.
    let batch: ServerOrderedBatch
    /// Its edges.
    let edges: SyncTimelineEdges
    /// The server positions of its events.
    let indexes: [Int]
    /// The `next_batch` position.
    let nextBatch: Int
}

/// A `/messages` response.
struct PageResponse: Sendable {
    /// The batch.
    let batch: ServerOrderedBatch
    /// Its evidence.
    let evidence: ContinuityEvidence
    /// The server positions of its events.
    let indexes: [Int]
}

/// A `/context` response.
struct ContextResponse: Sendable {
    /// The batch.
    let batch: ServerOrderedBatch
    /// The focus event.
    let focus: EventId
    /// The server positions of its events.
    let indexes: [Int]
    /// Its tokens.
    let edges: ContextEdges
}

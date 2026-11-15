import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestTime
import Foundation

/// Alice's `/sync` against tuwunel (or another server `fetch` reaches), applied to her store the way DC's batch applier does it for joined rooms
/// (DC 6.4 step 5, backbone 2.7), so pagination and repair meet real tokens, real gaps and real quarantines
/// before the sync engine of W6.1 exists.
///
/// Each joined room is applied inside its own savepoint: its state through `RoomStateIngest`, its receipts and
/// `m.fully_read` through `ReceiptIngest`, its timeline through `TimelineMerge` at the live end, then the
/// receipts of placed events are resolved. The test hook `failRooms` throws inside the savepoint of the named
/// rooms after their state was written, and the room is quarantined with `QuarantineWrite`, exactly where the
/// batch applier does it. Requests go straight to tuwunel (not through the proxy), so the proxy counts only
/// W5.2's requests. This is test scaffolding, not the sync engine: no to-device, no filters beyond the
/// timeline limit, one segment per response.
actor SyncDriver {
    /// Where each `/sync` is answered: Alice's `/sync` with the given query, as the server's JSON.
    private let fetch: @Sendable ([String: String]) async throws -> JSONDocument
    /// Alice.
    private let me: UserId
    /// The clocks the commits are stamped with.
    private let time: TimeSource
    /// The store's writer.
    private let writer: FencedWriter
    /// The quarantine write.
    private let quarantine: QuarantineWrite
    /// The last `next_batch`.
    private(set) var since: String?
    /// Rooms whose savepoint the hook fails.
    private var failing: Set<RoomId> = []

    /// A driver applying Alice's sync to `writer`'s store.
    init(net: NetFixture, writer: FencedWriter, quarantine: QuarantineWrite) {
        self.init(
            me: net.alice.userID, time: net.clocks.timeSource, writer: writer, quarantine: quarantine,
            fetch: { query in
                try await net.server.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/sync", query: query), as: net.alice)
                    .requiring(status: 200..<300, path: "sync").document()
            })
    }

    /// A driver applying `me`'s sync, answered by `fetch`, to `writer`'s store, its commits stamped on `time`.
    init(
        me: UserId, time: TimeSource, writer: FencedWriter, quarantine: QuarantineWrite,
        fetch: @escaping @Sendable ([String: String]) async throws -> JSONDocument
    ) {
        self.fetch = fetch
        self.me = me
        self.time = time
        self.writer = writer
        self.quarantine = quarantine
    }

    /// Arms the hook for `rooms` (empty disarms it).
    func failRooms(_ rooms: Set<RoomId>) {
        failing = rooms
    }

    /// One `/sync` with timeline limit `limit`, applied in one transaction.
    @discardableResult
    func sync(limit: Int) async throws -> AppliedSync {
        let filter: JSONValue = ["room": ["timeline": ["limit": .number(JSONNumber(limit))], "state": ["lazy_load_members": false]]]
        var query = ["timeout": "0", "filter": String(decoding: filter.encoded(), as: UTF8.self)]
        if let since {
            query["since"] = since
        }
        let document = try await fetch(query)
        let root = document.root
        let nextBatch = try root.decode(String.self, at: "next_batch")
        let rooms = try Self.joinedRooms(root, limit: try TimelineLimit(limit), initial: since == nil)
        let edges = SyncEdges(since: since, nextBatch: nextBatch)
        let kind: SyncBatchKind = since == nil ? .skeleton(.initialLogin) : .incremental(.unobserved)
        let failing = self.failing
        let me = self.me
        let quarantine = self.quarantine
        let now = time.continuousNow
        let applied = try await writer.write(
            .syncBatch(.random(), kind, .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: 0, count: 32))),
            context: CommitContext(attention: .none, now: now, receivedAt: now)
        ) { txn throws(StoreFailure) in
            var result: [RoomId: RoomApplication] = [:]
            for room in rooms {
                result[room.delta.room] = try Self.apply(
                    room, edges: edges, kind: kind, failing: failing.contains(room.delta.room), me: me, quarantine: quarantine, in: &txn)
            }
            return result
        }.value
        since = nextBatch
        return AppliedSync(
            nextBatch: nextBatch, rooms: applied, serverUnread: Dictionary(uniqueKeysWithValues: rooms.map { ($0.delta.room, $0.serverUnread) }),
            limited: Dictionary(uniqueKeysWithValues: rooms.map { ($0.delta.room, $0.delta.timeline.limited) }))
    }

    /// Applies one room inside its savepoint, quarantining it when the savepoint throws.
    private static func apply(
        _ room: ReceivedRoom, edges: SyncEdges, kind: SyncBatchKind, failing: Bool, me: UserId, quarantine: QuarantineWrite,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> RoomApplication {
        let delta = room.delta
        do {
            return try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                _ = try RoomStateIngest(account: me).apply(delta, from: .stream(kind), in: &txn)
                if failing {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "test hook in room ingest"))
                }
                try ReceiptIngest(account: me).apply(delta.receipts.compactMap(\.validValue), room: delta.room, in: &txn)
                for data in delta.accountData.compactMap(\.validValue) where data.type.rawValue == "m.fully_read" {
                    if let target = try? data.content.view.decode(EventId.self, at: "event_id") {
                        try ReceiptIngest(account: me).applyFullyRead(target, room: delta.room, in: &txn)
                    }
                }
                let timelineEdges = SyncTimelineEdges(
                    timeline: delta.timeline, since: try edges.since.map { text throws(StoreFailure) in try Self.syncToken(text) }, epoch: 1)
                let batch: ServerOrderedBatch
                do {
                    batch = try ServerOrderedBatch(room: delta.room, events: room.events, arrival: .liveSync, edges: .sync(timelineEdges))
                } catch {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "repeated event in a sync timeline"))
                }
                let evidence = ContinuityEvidence.ofSync(
                    timelineEdges, eventCount: room.events.count, liveEnd: try TimelineMerge.liveEnd(of: delta.room, in: txn))
                let outcome = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn)
                try ReceiptResolution.resolve(after: outcome, room: delta.room, account: me, in: &txn)
                guard case .applied(let report) = outcome else {
                    return .applied(nil)
                }
                return .applied(report)
            }
        } catch {
            guard case .isolatable = error.scope else {
                throw error
            }
            let quarantined = QuarantinedDelta(
                delta: delta, failure: error, raw: .plain(room.raw),
                stream: QuarantineStreamEdges(
                    since: try edges.since.map { text throws(StoreFailure) in try Self.syncToken(text) }, nextBatch: try Self.syncToken(edges.nextBatch),
                    epoch: 1), batch: kind)
            return .quarantined(try quarantine.write(quarantined, trace: .random(), in: &txn))
        }
    }

    /// The joined rooms of a response.
    private static func joinedRooms(_ root: JSONView, limit: TimelineLimit, initial: Bool) throws -> [ReceivedRoom] {
        guard let joined = root[JSONKey("rooms")]?[JSONKey("join")] else {
            return []
        }
        return try joined.members().map { member in
            let room = try RoomId(member.key.rawValue)
            let view = member.value
            let state = try (view[JSONKey("state")]?[JSONKey("events")]?.elements() ?? []).map { TimelineEvent.decode($0, room: .container(room)) }
            let timelineView = view[JSONKey("timeline")]
            let timeline = try (timelineView?[JSONKey("events")]?.elements() ?? []).map { TimelineEvent.decode($0, room: .container(room)) }
            let limited: LimitedFlag =
                switch try timelineView?.decodeIfPresent(Bool.self, at: "limited") {
                case .some(true): .limited
                case .some(false): .notLimited
                case .none: .absent
                }
            let prevBatch = try timelineView?.decodeIfPresent(String.self, at: "prev_batch").map { try PaginationToken($0) }
            let receipts = try (view[JSONKey("ephemeral")]?[JSONKey("events")]?.elements() ?? []).flatMap { event -> [Decoded<ReceiptEntry>] in
                guard try event.decode(String.self, at: "type") == "m.receipt", let content = event[JSONKey("content")] else {
                    return []
                }
                return ReceiptEntry.entries(of: try EventContentView(content))
            }
            let accountData = try (view[JSONKey("account_data")]?[JSONKey("events")]?.elements() ?? []).map { Decoded<AccountDataEvent>.decode(from: $0) }
            let delta = RoomDelta(
                room: room, section: .join, state: .beforeThenTimeline(StateBlock(events: state), scope: initial ? .complete(types: StateTypeSelection(types: .all, members: .complete)) : .delta),
                timeline: TimelineBatch(events: timeline, limited: limited, prevBatch: prevBatch, requestedLimit: limit), receipts: receipts,
                accountData: accountData, hints: .none)
            let events = timeline.compactMap { decoded -> BatchEvent? in
                guard case .valid(let event, let raw) = decoded else {
                    return nil
                }
                return BatchEvent(event, raw: raw.bytes)
            }
            let unread = view[JSONKey("unread_notifications")]
            let serverUnread = ServerUnread(
                notifications: try unread?.decodeIfPresent(Int64.self, at: "notification_count") ?? 0,
                highlights: try unread?.decodeIfPresent(Int64.self, at: "highlight_count") ?? 0)
            return ReceivedRoom(delta: delta, events: events, raw: view.raw.bytes, serverUnread: serverUnread)
        }
    }

    /// A sync token from text.
    private static func syncToken(_ text: String) throws(StoreFailure) -> SyncToken {
        do {
            return try SyncToken(text)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "unusable sync token"))
        }
    }
}

/// One joined room of a response.
struct ReceivedRoom: Sendable {
    /// The normalised delta.
    let delta: RoomDelta
    /// The timeline's valid events.
    let events: [BatchEvent]
    /// The room's raw JSON.
    let raw: [UInt8]
    /// tuwunel's `unread_notifications` for the room.
    let serverUnread: ServerUnread
}

/// tuwunel's own counts of one room (`unread_notifications`), the third-party oracle of the unread counts.
struct ServerUnread: Sendable, Equatable {
    /// `notification_count`, zero when absent.
    let notifications: Int64
    /// `highlight_count`, zero when absent.
    let highlights: Int64
}

/// The tokens of one request.
struct SyncEdges: Sendable {
    /// `since`, absent for the first request.
    let since: String?
    /// `next_batch`.
    let nextBatch: String
}

/// What one sync did.
struct AppliedSync: Sendable {
    /// The response's `next_batch`.
    let nextBatch: String
    /// Each joined room's outcome.
    let rooms: [RoomId: RoomApplication]
    /// tuwunel's counts of each joined room.
    let serverUnread: [RoomId: ServerUnread]
    /// Whether each joined room's timeline was limited.
    let limited: [RoomId: LimitedFlag]
}

/// How one room was applied.
enum RoomApplication: Sendable {
    /// Merged, with the merge's report.
    case applied(MergeReport?)
    /// Quarantined.
    case quarantined(QuarantineOutcome)
}

/// Valid values of per-item decodes.
extension Decoded {
    /// The value, when it decoded.
    var validValue: Value? {
        guard case .valid(let value, _) = self else {
            return nil
        }
        return value
    }
}

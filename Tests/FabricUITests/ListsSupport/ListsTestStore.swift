import CryptoKit
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRichText
import FabricRuntime
import FabricSearch
import FabricStore
@testable import FabricSync
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import Foundation

/// One owned account store with every module of the production composition and DC's room-list projections, written
/// only through DC's production writers (room state through `RoomStateIngest`, events through `TimelineMerge` in sync
/// commits, with redactions settled by `RedactionCascade`), so the views under test read exactly what an owner's store
/// holds.
///
/// Weaker oracle for what DC computes: the projections are DC's own, checked against tuwunel by DC's suites; these
/// tests check what the timeline and the lists make of them.
///
/// The store is cloned from the process's account-store template (`StoreTemplates`) instead of created, and every
/// function that touches it runs on the global executor (`@concurrent`): the UI tests call it from the main actor, which
/// all of them share, so SQLite work there would hold every other UI test up. Commits are stamped with the manual
/// time source's reading, never the real clock.
struct ListsStore: Sendable {
    /// The account's user.
    static let me = try! UserId("@me:example.org")
    /// Another member.
    static let alice = try! UserId("@alice:example.org")
    /// Another member.
    static let bob = try! UserId("@bob:example.org")
    /// The account's key.
    static let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// The account's device.
    static let own = OwnDevice(user: me, device: try! DeviceId("LISTDEVICE"), account: account)

    /// The store's location.
    let store: StoreLocation
    /// The owner's writer.
    let writer: FencedWriter
    /// The writer's change feed.
    let feed: ChangeFeed
    /// Reader connections.
    let readers: ReaderPool
    /// The time whose continuous reading stamps every commit.
    let time: ManualTimeSource

    /// A new store under a scratch folder, in `awaitingFirstSync` as a freshly created store is, whose commits are
    /// stamped by `time`.
    @concurrent
    static func make(
        named name: String = "lists", time: ManualTimeSource = ManualTimeSource(), plaintext: any RelationPlaintextSource = ListsNoPlaintext()
    ) async throws -> ListsStore {
        let root = try TestScratch.newFolder(named: name)
        let store = StoreLocation(root: FabricPaths(root: root), account: account)
        let modules = try AccountComposition.accountModules()
        _ = try await StoreTemplates.createAccountStore(store, modules: modules, creator: .app)
        let keys = ListsKeys()
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "hidden", quote: "quote", codeBlock: "code", listItem: "item")
        let registry = try ProjectionRegistry([
            RelationsIndex(ownUser: me, plaintext: plaintext), RoomSummary(ownUser: me, plaintext: plaintext, previewWords: words),
            UnreadCounts(account: me, plaintext: plaintext), RoomListOrder(), SpaceGraph(),
            SearchIndex(ownUser: me, plaintext: DecryptedPayloadSearchSource(), clock: FixedSearchReceiveClock(ServerInstant(milliseconds: 1_800_000_000_000))),
        ])
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let feed = ChangeFeed()
        let writer = try FencedWriter(store: store, lease: lease, registry: registry, sealing: keys, feed: feed)
        let readers = try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: keys)
        return ListsStore(store: store, writer: writer, feed: feed, readers: readers, time: time)
    }

    /// Joins `room` named `name` with the account and `members` joined.
    @concurrent
    func join(_ room: RoomId, name: String, members: [UserId] = []) async throws {
        try await joinAll([ListsRoom(room: room, name: name, members: members)])
    }

    /// Joins every room of `rooms` in one commit: one segment of a skeleton sync.
    @concurrent
    func joinAll(_ rooms: [ListsRoom]) async throws {
        let deltas = try rooms.map { try Self.delta(for: $0) }
        let ingest = RoomStateIngest(account: Self.me)
        _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
            for delta in deltas {
                _ = try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                    try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
                }
            }
        }
    }

    /// Records an invite to `room` from Bob with the stripped events of `stripped` (JSON texts) after Bob's own invite
    /// event for the account, as a sync's `rooms.invite` section stores it.
    @concurrent
    func invite(_ room: RoomId, stripped: [String]) async throws {
        let own = #"{"type":"m.room.member","state_key":"@me:example.org","sender":"@bob:example.org","content":{"membership":"invite"}}"#
        let events = try ([own] + stripped).map { text in
            Decoded<StrippedStateEvent>.decode(from: try JSONDocument.parse(Array(text.utf8)).root)
        }
        let delta = RoomDelta(
            room: room, section: .invite(StrippedRoomState(events: events)), state: .after(StateBlock(events: []), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: Self.me)
        _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
            _ = try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// Records the account's own knock on `room`, as a sync's `rooms.knock` section stores it.
    @concurrent
    func knock(_ room: RoomId) async throws {
        let own = #"{"type":"m.room.member","state_key":"@me:example.org","sender":"@me:example.org","content":{"membership":"knock"}}"#
        let events = [Decoded<StrippedStateEvent>.decode(from: try JSONDocument.parse(Array(own.utf8)).root)]
        let delta = RoomDelta(
            room: room, section: .knock(StrippedRoomState(events: events)), state: .after(StateBlock(events: []), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: Self.me)
        _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
            _ = try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// Places `messages` at the live ends of their rooms in one live sync commit.
    @discardableResult
    @concurrent
    func sync(_ messages: [ListsMessage]) async throws -> CommitRecord {
        try await merge(messages, edges: Self.edges)
    }

    /// Sets the state events `state` and places `messages` at the live ends of their rooms in one live sync commit, as
    /// one sync response carrying a room's state change and new events does: the state goes through `RoomStateIngest`
    /// as a delta, the events through `TimelineMerge`.
    @discardableResult
    @concurrent
    func sync(_ messages: [ListsMessage], state: [ListsMessage]) async throws -> CommitRecord {
        try await merge(messages, edges: Self.edges, state: state)
    }

    /// Merges `messages` (oldest first) into `gap` of `room` as one backward `/messages` page, as the history sync and a
    /// scroll up write one; `end` is the token of the next older page, absent when the page reached the room's start.
    @discardableResult
    @concurrent
    func fill(_ gap: GapID, with messages: [ListsMessage], in room: RoomId, end: String?) async throws -> CommitRecord {
        let token = try end.map { try PaginationToken($0) }
        let batch = try ServerOrderedBatch(room: room, events: try messages.map { try $0.batchEvent() }, arrival: .pagination, edges: .page)
        let origin = CommitOrigin.syncBatch(
            TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: 7, count: 32)))
        return try await writer.write(origin, context: context) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                let evidence = ContinuityEvidence.paginationResponse(end: token, bound: .unbounded)
                switch try TimelineMerge.apply(batch, at: .gap(gap, .backward), evidence: evidence, in: &txn) {
                case .applied: break
                case .siteGone(let gap): throw .constraint(ConstraintName(kind: .storeInvariant, detail: "site \(gap) gone"))
                }
                _ = try RedactionCascade(eraser: NoStoredPayloads()).settle(
                    stored: batch.events.map(\.id), room: room, rules: KnownRoomVersion.v11.rules, in: &txn)
            }
        }.record
    }

    /// Places `message`, an event this device sent under `transaction`, at its room's live end in one live sync commit
    /// that links the two (`event_txn`), as `OutgoingReconciliation` links them when the event comes back.
    @discardableResult
    @concurrent
    func syncSent(_ message: ListsMessage, transaction: TransactionId) async throws -> CommitRecord {
        try await merge([message], edges: Self.edges, sent: [message.id: transaction])
    }

    /// Links `event`, already stored, to `transaction` in a commit of its own, as `SendRecording` does when a send's
    /// answer arrives after its event (a server that left `transaction_id` off the event it synced back).
    @concurrent
    func link(_ event: EventId, to transaction: TransactionId) async throws {
        _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
            guard case .interned(let reference) = try txn.lookup(event) else {
                return
            }
            try txn.execute(EventTransactionInsert.link, Parameters(transaction.rawValue, reference.nid, nil), effect: .bookkeeping)
        }
    }

    /// Places `messages` as a limited sync timeline whose `prev_batch` is `prevBatch`, so DC records a gap before them.
    @discardableResult
    @concurrent
    func syncLimited(_ messages: [ListsMessage], prevBatch: String) async throws -> CommitRecord {
        let edges = SyncTimelineEdges(
            limited: .limited, prevBatch: try PaginationToken(prevBatch), requestedLimit: try TimelineLimit(max(messages.count, 1)), since: nil, epoch: 1)
        return try await merge(messages, edges: edges)
    }

    /// Stores one room account-data event of `type` with `content` (a JSON object) in a live sync commit, through the
    /// room ingest's own writer (`RoomAccountDataIngest`, DC 6.4 step 5e), as a `/sync` response's `account_data`
    /// section delivers it.
    @concurrent
    func syncRoomAccountData(_ room: RoomId, type: String, content: String) async throws {
        let event = Decoded<AccountDataEvent>.decode(from: try JSONDocument.parse(Array(#"{"type":"\#(type)","content":\#(content)}"#.utf8)).root)
        let origin = CommitOrigin.syncBatch(
            TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: 7, count: 32)))
        _ = try await writer.write(origin, context: context) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try RoomAccountDataIngest.apply([event], room: room, account: Self.me, in: &txn)
            }
        }
    }

    /// Releases the writer.
    @concurrent
    func release() async {
        await writer.release()
    }

    /// Merges `messages` at their rooms' live ends in one sync commit with `edges`, settling redactions in the same
    /// transaction as the batch pipeline does (DC 8.7).
    @concurrent
    private func merge(
        _ messages: [ListsMessage], edges: SyncTimelineEdges, state: [ListsMessage] = [], sent: [String: TransactionId] = [:]
    ) async throws -> CommitRecord {
        var order: [RoomId] = []
        var byRoom: [RoomId: [ListsMessage]] = [:]
        for message in messages {
            if byRoom[message.room] == nil {
                order.append(message.room)
            }
            byRoom[message.room, default: []].append(message)
        }
        let batches = try order.map { room in
            try ServerOrderedBatch(room: room, events: try (byRoom[room] ?? []).map { try $0.batchEvent() }, arrival: .liveSync, edges: .sync(edges))
        }
        let deltas = try Self.stateDeltas(state)
        let ingest = RoomStateIngest(account: Self.me)
        let origin = CommitOrigin.syncBatch(
            TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: 7, count: 32)))
        return try await writer.write(origin, context: context) { txn throws(StoreFailure) in
            for delta in deltas {
                _ = try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                    try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
                }
            }
            for batch in batches {
                try txn.isolated(.room(batch.room)) { txn throws(StoreFailure) in
                    let evidence = ContinuityEvidence.ofSync(edges, eventCount: batch.events.count, liveEnd: try TimelineMerge.liveEnd(of: batch.room, in: txn))
                    switch try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn) {
                    case .applied: break
                    case .siteGone(let gap): throw .constraint(ConstraintName(kind: .storeInvariant, detail: "site \(gap) gone"))
                    }
                    _ = try RedactionCascade(eraser: NoStoredPayloads()).settle(
                        stored: batch.events.map(\.id), room: batch.room, rules: KnownRoomVersion.v11.rules, in: &txn)
                    for event in batch.events {
                        guard let transaction = sent[event.id.rawValue], case .interned(let reference) = try txn.lookup(event.id) else {
                            continue
                        }
                        try txn.execute(EventTransactionInsert.link, Parameters(transaction.rawValue, reference.nid, nil), effect: .bookkeeping)
                    }
                }
            }
        }.record
    }

    /// One state delta per room of `events` (state events), as a sync response's `state` section of a joined room.
    private static func stateDeltas(_ events: [ListsMessage]) throws -> [RoomDelta] {
        var order: [RoomId] = []
        var byRoom: [RoomId: [Decoded<TimelineEvent>]] = [:]
        for event in events {
            if byRoom[event.room] == nil {
                order.append(event.room)
            }
            byRoom[event.room, default: []].append(try Self.event(event.json, in: event.room))
        }
        return try order.map { room in
            RoomDelta(
                room: room, section: .join, state: .after(StateBlock(events: byRoom[room] ?? []), scope: .delta),
                timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
                accountData: [], hints: .none)
        }
    }

    /// The state delta that joins `room`.
    private static func delta(for room: ListsRoom) throws -> RoomDelta {
        let local = String(room.room.rawValue.dropFirst().prefix { $0 != ":" })
        let typeField = room.kind == .space ? #","type":"m.space""# : ""
        var state = [
            try event(
                #"{"event_id":"$\#(local)-create","type":"m.room.create","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"room_version":"11"\#(typeField)}}"#,
                in: room.room),
            try event(
                #"{"event_id":"$\#(local)-name","type":"m.room.name","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"name":"\#(room.name)"}}"#,
                in: room.room),
        ]
        for (index, child) in room.children.enumerated() {
            let order = room.childOrders[child].map { #","order":"\#($0)""# } ?? ""
            state.append(
                try event(
                    #"{"event_id":"$\#(local)-child\#(index)","type":"m.space.child","state_key":"\#(child.rawValue)","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"via":["example.org"]\#(order)}}"#,
                    in: room.room))
        }
        if let avatar = room.avatar {
            state.append(
                try event(
                    #"{"event_id":"$\#(local)-avatar","type":"m.room.avatar","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"url":"mxc://example.org/\#(avatar)"}}"#,
                    in: room.room))
        }
        for (index, user) in ([me] + room.members).enumerated() {
            let display = String(user.rawValue.dropFirst().prefix { $0 != ":" }).capitalized
            state.append(
                try event(
                    #"{"event_id":"$\#(local)-member\#(index)","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000000000,"content":{"membership":"join","displayname":"\#(display)"}}"#,
                    in: room.room))
        }
        return RoomDelta(
            room: room.room, section: .join,
            state: .after(StateBlock(events: state), scope: .complete(types: StateTypeSelection(types: .all, members: room.memberLoading))),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
    }

    /// The continuity of every test sync: a continuous incremental response.
    static var edges: SyncTimelineEdges {
        SyncTimelineEdges(limited: .notLimited, prevBatch: nil, requestedLimit: try! TimelineLimit(1_000), since: try! SyncToken("s0"), epoch: 1)
    }

    /// A commit context stamped with the time source's continuous reading.
    var context: CommitContext {
        let now = time.timeSource.continuousNow
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }

    /// An event of `room` decoded from JSON text.
    static func event(_ json: String, in room: RoomId) throws -> Decoded<TimelineEvent> {
        TimelineEvent.decode(try JSONDocument.parse(Array(json.utf8)).root, room: .container(room))
    }
}

/// A room a test joins.
struct ListsRoom: Sendable {
    /// The room.
    let room: RoomId
    /// Its name.
    let name: String
    /// Joined members besides the account.
    let members: [UserId]
    /// Whether it is a space.
    let kind: ListsRoomKind
    /// The rooms a space names as its children.
    let children: [RoomId]
    /// The `order` of a child's `m.space.child` event, by child; a child without one has none.
    let childOrders: [RoomId: String]
    /// Whether the members arrive lazily loaded, which leaves the member list partial.
    let memberLoading: MemberLoading
    /// The media ID of the room's avatar on `example.org`, when it has one.
    let avatar: String?

    /// A room from its parts.
    init(
        room: RoomId, name: String, members: [UserId] = [], kind: ListsRoomKind = .room, children: [RoomId] = [], memberLoading: MemberLoading = .complete,
        avatar: String? = nil, childOrders: [RoomId: String] = [:]
    ) {
        self.room = room
        self.childOrders = childOrders
        self.name = name
        self.members = members
        self.kind = kind
        self.children = children
        self.memberLoading = memberLoading
        self.avatar = avatar
    }
}

/// Whether a test room is a space.
enum ListsRoomKind: Sendable {
    /// An ordinary room.
    case room
    /// A space.
    case space
}

/// One message a test places.
struct ListsMessage: Sendable {
    /// Its room.
    let room: RoomId
    /// Its ID.
    let id: String
    /// Its sender.
    let sender: UserId
    /// Its event type.
    let type: String
    /// Its content object as JSON text.
    let content: String
    /// Its server timestamp in milliseconds.
    let timestamp: Int64
    /// Its state key, for a state event.
    let stateKey: String?

    /// A text message.
    init(_ id: String, in room: RoomId, from sender: UserId = ListsStore.alice, body: String, at timestamp: Int64 = 1_700_000_100_000) {
        self.init(id, in: room, from: sender, type: "m.room.message", content: #"{"msgtype":"m.text","body":"\#(body)"}"#, at: timestamp)
    }

    /// An event of `type` with `content`; a state event when `stateKey` is given.
    init(_ id: String, in room: RoomId, from sender: UserId, type: String, content: String, at timestamp: Int64, stateKey: String? = nil) {
        self.room = room
        self.id = id
        self.sender = sender
        self.type = type
        self.content = content
        self.timestamp = timestamp
        self.stateKey = stateKey
    }

    /// The event's JSON text, as a server sends it.
    var json: String {
        let state = stateKey.map { #","state_key":"\#($0)""# } ?? ""
        return #"{"event_id":"\#(id)","type":"\#(type)","sender":"\#(sender.rawValue)","origin_server_ts":\#(timestamp)\#(state),"content":\#(content)}"#
    }

    /// The batch form DC merges.
    func batchEvent() throws -> BatchEvent {
        guard case .valid(let event, let raw) = try ListsStore.event(json, in: room) else {
            throw ListsStoreError.undecodable(id)
        }
        return BatchEvent(event, raw: raw.bytes)
    }
}

/// Why a fixture write failed.
enum ListsStoreError: Error {
    /// A test event's envelope did not decode.
    case undecodable(String)
}

/// Decrypted payloads: none, every test event is clear.
final class ListsNoPlaintext: RelationPlaintextSource {
    /// No payloads.
    init() {}

    /// Not decrypted.
    func plaintext(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RelationPlaintext {
        .notDecrypted
    }

    /// Not decrypted.
    func plaintext(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RelationPlaintext {
        .notDecrypted
    }
}

/// A sealing key source holding one fixed key.
final class ListsKeys: SealingKeyProvider {
    /// The key.
    private let key = try! SealingKey(SecretBytes(Array(SHA256.hash(data: Data("fabric lists tests".utf8)))))

    /// A source of the fixed key.
    init() {}

    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        .available(key)
    }
}

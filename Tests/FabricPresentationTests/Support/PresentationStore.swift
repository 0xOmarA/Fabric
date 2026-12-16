import CryptoKit
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRichText
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation

/// One owned account store with every module of the production composition and DC's room-list projections
/// (relations, summaries, counts, list order, space graph), written only through DC's production writers: room
/// state through `RoomStateIngest` and events through `TimelineMerge` in live sync commits.
///
/// Views under test read it through its reader pool and listen to its writer's change feed, exactly as they read
/// an owner's store in the app. Weaker oracle for what DC computes: the projections are DC's own, checked against
/// tuwunel by DC's suites; these tests check what presentation makes of them.
///
/// The store is cloned from the process's template of the account modules (`StoreTemplates`), and `make` and
/// `composed` are `@concurrent`: opening the lease, the writer and the readers blocks on SQLite, which must never hold
/// the main actor every `@MainActor` test of the process queues on (docs/TESTING.md 2, Stores).
struct PresentationStore: Sendable {
    /// The account's user.
    static let me = try! UserId("@me:example.org")
    /// Another member.
    static let alice = try! UserId("@alice:example.org")
    /// Another member.
    static let bob = try! UserId("@bob:example.org")
    /// The account's key.
    static let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// This device of the account.
    static let device = try! DeviceId("PRESENTATION")
    /// This device as EI names it.
    static let own = OwnDevice(user: me, device: device, account: account)

    /// The store's location.
    let store: StoreLocation
    /// The owner's writer.
    let writer: FencedWriter
    /// The writer's change feed.
    let feed: ChangeFeed
    /// Reader connections.
    let readers: ReaderPool

    /// A new store under a scratch folder, made off the main actor.
    @concurrent static func make() async throws -> PresentationStore {
        let plaintext = DecryptedRelationPlaintext()
        return try await make(
            projections: [
                RelationsIndex(ownUser: me, plaintext: plaintext), RoomSummary(ownUser: me, plaintext: plaintext, previewWords: words),
                UnreadCounts(account: me, plaintext: plaintext), RoomListOrder(), SpaceGraph(),
                SearchIndex(
                    ownUser: me, plaintext: DecryptedPayloadSearchSource(), clock: FixedSearchReceiveClock(ServerInstant(milliseconds: 1_800_000_000_000))),
            ])
    }

    /// A new store whose writer runs every projection a running account registers (`AccountComposition`), the
    /// notification ledger included: for capability tests of what the ledger records and presentation reads. Made off
    /// the main actor.
    @concurrent static func composed() async throws -> PresentationStore {
        let composition = try AccountComposition(
            device: own, homeserverClock: ObservedHomeserverClock(continuous: ManualClock()), vocabulary: words, access: .member)
        return try await make(projections: composition.projections)
    }

    /// A new store whose writer runs only DC's relations index, made off the main actor: for timeline-window tests that
    /// seed hundreds of events and read no other projection, so the seeding commit does not also index summaries,
    /// counts, list order, the space graph and search for every event.
    @concurrent static func relationsOnly() async throws -> PresentationStore {
        try await make(projections: [RelationsIndex(ownUser: me, plaintext: DecryptedRelationPlaintext())])
    }

    /// The words previews insert.
    static let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "hidden", quote: "quote", codeBlock: "code", listItem: "item")

    /// A new store under a scratch folder whose writer runs `projections`, cloned from the process's template.
    @concurrent private static func make(projections: [any Projection]) async throws -> PresentationStore {
        let root = try TestScratch.newFolder(named: "presentation")
        let store = StoreLocation(root: FabricPaths(root: root), account: account)
        let modules = try AccountComposition.accountModules()
        _ = try await StoreTemplates.createAccountStore(store, modules: modules, creator: .app)
        let keys = PresentationKeys()
        let registry = try ProjectionRegistry(projections)
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let feed = ChangeFeed()
        let writer = try FencedWriter(store: store, lease: lease, registry: registry, sealing: keys, feed: feed)
        let readers = try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: keys)
        return PresentationStore(store: store, writer: writer, feed: feed, readers: readers)
    }

    /// Joins `room` named `name` with the account and `members` joined, created by `creator` (Alice unless given); with
    /// `lazyMembers` the snapshot carries lazily loaded members, so the member list stays partial; `extra` adds state
    /// events (JSON) to the snapshot.
    func join(
        _ room: RoomId, name: String, members: [UserId] = [], creator: UserId = PresentationStore.alice, lazyMembers: MemberLoading = .complete,
        state extra: [String] = []
    ) async throws {
        let delta = try Self.joinDelta(room, name: name, members: members, creator: creator, lazyMembers: lazyMembers, state: extra)
        let ingest = RoomStateIngest(account: Self.me)
        _ = try await writer.write(.commandImport(TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// Joins every room of `rooms`, the one at index `n` named "Room n", with the account and `members` joined, in one
    /// commit: a test that needs many rooms pays one transaction, not one per room.
    func joinAll(_ rooms: [RoomId], members: [UserId] = []) async throws {
        let deltas = try rooms.enumerated().map {
            try Self.joinDelta($0.element, name: "Room \($0.offset)", members: members, creator: Self.alice, lazyMembers: .complete, state: [])
        }
        let ingest = RoomStateIngest(account: Self.me)
        _ = try await writer.write(.commandImport(TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
            for delta in deltas {
                _ = try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                    try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
                }
            }
        }
    }

    /// The `join` section delta of `room` that `join` and `joinAll` apply.
    private static func joinDelta(
        _ room: RoomId, name: String, members: [UserId], creator: UserId, lazyMembers: MemberLoading, state extra: [String]
    ) throws -> RoomDelta {
        let local = String(room.rawValue.dropFirst().prefix { $0 != ":" })
        var state = [
            try Self.event(
                #"{"event_id":"$\#(local)-create","type":"m.room.create","state_key":"","sender":"\#(creator.rawValue)","origin_server_ts":1700000000000,"content":{"room_version":"11"}}"#,
                in: room),
            try Self.event(#"{"event_id":"$\#(local)-name","type":"m.room.name","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"name":"\#(name)"}}"#, in: room),
        ]
        for json in extra {
            state.append(try Self.event(json, in: room))
        }
        for (index, user) in ([Self.me] + members).enumerated() {
            let display = String(user.rawValue.dropFirst().prefix { $0 != ":" }).capitalized
            state.append(
                try Self.event(
                    #"{"event_id":"$\#(local)-member\#(index)","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000000000,"content":{"membership":"join","displayname":"\#(display)"}}"#,
                    in: room))
        }
        let delta = RoomDelta(
            room: room, section: .join,
            state: .after(StateBlock(events: state), scope: .complete(types: StateTypeSelection(types: .all, members: lazyMembers))),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        return delta
    }

    /// Places `messages` at the live ends of their rooms in one live sync commit (one segment of a catch-up).
    @discardableResult
    func sync(_ messages: [TestMessage]) async throws -> CommitRecord {
        try await merge(messages, edges: Self.edges)
    }

    /// Places `messages` as a limited sync timeline of one room whose `prev_batch` is `prevBatch`, so the merge
    /// records a gap before them.
    @discardableResult
    func syncLimited(_ messages: [TestMessage], prevBatch: String) async throws -> CommitRecord {
        let edges = SyncTimelineEdges(
            limited: .limited, prevBatch: try PaginationToken(prevBatch), requestedLimit: try TimelineLimit(messages.count), since: nil, epoch: 1)
        return try await merge(messages, edges: edges)
    }

    /// Merges `messages` at their rooms' live ends in one sync commit with `edges`, then applies their redactions as the
    /// batch pipeline does (`RedactionCascade`, DC 8.7).
    private func merge(_ messages: [TestMessage], edges: SyncTimelineEdges) async throws -> CommitRecord {
        var order: [RoomId] = []
        var byRoom: [RoomId: [TestMessage]] = [:]
        for message in messages {
            if byRoom[message.room] == nil {
                order.append(message.room)
            }
            byRoom[message.room, default: []].append(message)
        }
        let batches = try order.map { room in
            try ServerOrderedBatch(room: room, events: try (byRoom[room] ?? []).map { try $0.batchEvent() }, arrival: .liveSync, edges: .sync(edges))
        }
        let origin = CommitOrigin.syncBatch(
            TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: 7, count: 32)))
        return try await writer.write(origin, context: Self.context) { txn throws(StoreFailure) in
            for batch in batches {
                try txn.isolated(.room(batch.room)) { txn throws(StoreFailure) in
                    let evidence = ContinuityEvidence.ofSync(edges, eventCount: batch.events.count, liveEnd: try TimelineMerge.liveEnd(of: batch.room, in: txn))
                    switch try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn) {
                    case .applied: break
                    case .siteGone(let gap): throw .constraint(ConstraintName(kind: .storeInvariant, detail: "site \(gap) gone"))
                    }
                    _ = try RedactionCascade(eraser: NoStoredPayloads()).settle(
                        stored: batch.events.map(\.id), room: batch.room, rules: KnownRoomVersion.v11.rules, in: &txn)
                }
            }
        }.record
    }

    /// Stores one room account-data event of `type` with `content` (a JSON object) in a live sync commit, through the
    /// room ingest's own writer (`RoomAccountDataIngest`, DC 6.4 step 5e), as a `/sync` response's `account_data`
    /// section delivers it.
    func syncRoomAccountData(_ room: RoomId, type: String, content: String) async throws {
        let event = Decoded<AccountDataEvent>.decode(from: try JSONDocument.parse(Array(#"{"type":"\#(type)","content":\#(content)}"#.utf8)).root)
        let origin = CommitOrigin.syncBatch(
            TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: 7, count: 32)))
        _ = try await writer.write(origin, context: Self.context) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try RoomAccountDataIngest.apply([event], room: room, account: Self.me, in: &txn)
            }
        }
    }

    /// Stores the global `m.push_rules` document `content` (a JSON object) in a live sync commit through the sync
    /// pipeline's own writer (`GlobalAccountData`), which marks `pushRules` at the account. Rules the document leaves out
    /// are the spec's defaults (`PushRuleset`).
    func syncPushRules(_ content: String) async throws {
        try await syncGlobalAccountData(type: "m.push_rules", content: content)
    }

    /// Stores the global account-data event of `type` with `content` (a JSON object) in a live sync commit through the
    /// sync pipeline's own writer (`GlobalAccountData`): `m.direct` marks the rooms it lists direct (DC 9.5).
    func syncGlobalAccountData(type: String, content: String) async throws {
        let event = Decoded<AccountDataEvent>.decode(from: try JSONDocument.parse(Array(#"{"type":"\#(type)","content":\#(content)}"#.utf8)).root)
        let origin = CommitOrigin.syncBatch(
            TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: 7, count: 32)))
        _ = try await writer.write(origin, context: Self.context) { txn throws(StoreFailure) in
            try GlobalAccountData.write([event], creator: IntentCreator(kinds: IntentKindRegistry()), trace: TraceID.random(), in: &txn)
        }
    }

    /// Places `messages` (oldest first) of `room` as the island a `/context` answer focused on `focus` leaves (DC 7.5),
    /// bounded by the answer's `start` and `end` tokens, in one focus pagination commit.
    ///
    /// The island stays a sequence of its own here: nothing in this store fills its gaps into the room's sequence, so
    /// a window cursor of the island never goes away under a test. The fault that needs that merge (a jump's window
    /// moved onto an island cursor read nothing once a gap's fill merged the island into the room: a blank list after
    /// a link, 2026-11-17) is forced only against a real server, by `TimelineJumpServerTests` (FabricIntegrationTests).
    func island(_ messages: [TestMessage], in room: RoomId, focus: String, start: String, end: String) async throws {
        let edges = ContextEdges(start: try PaginationToken(start), end: try PaginationToken(end))
        let batch = try ServerOrderedBatch(room: room, events: try messages.map { try $0.batchEvent() }, arrival: .context, edges: .context(edges))
        let focused = try EventId(focus)
        _ = try await writer.write(.pagination(TraceID.random(), .focus), context: Self.context) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                switch try TimelineMerge.apply(batch, at: .island(focus: focused), evidence: .none, in: &txn) {
                case .applied: return
                case .siteGone(let gap): throw .constraint(ConstraintName(kind: .storeInvariant, detail: "site \(gap) gone"))
                }
            }
        }
    }

    /// Runs `body` in one fenced write.
    func write(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Void) async throws {
        _ = try await writer.write(.commandImport(TraceID.random()), context: Self.context, body)
    }

    /// Releases the writer.
    func release() async {
        await writer.release()
    }

    /// The continuity of every test sync: a continuous incremental response.
    static var edges: SyncTimelineEdges {
        SyncTimelineEdges(limited: .notLimited, prevBatch: nil, requestedLimit: try! TimelineLimit(1_000), since: try! SyncToken("s0"), epoch: 1)
    }

    /// The clock commit contexts read: nothing advances it, so every fixture commit carries the same instant and no
    /// outcome can depend on when a test runs.
    static let clock = ManualClock()

    /// A commit context at the fixture clock's instant.
    static var context: CommitContext {
        let now = clock.continuousInstant
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }

    /// An event of `room` decoded from JSON text.
    static func event(_ json: String, in room: RoomId) throws -> Decoded<TimelineEvent> {
        TimelineEvent.decode(try JSONDocument.parse(Array(json.utf8)).root, room: .container(room))
    }
}

/// One message a test places.
struct TestMessage: Sendable {
    /// Its room.
    let room: RoomId
    /// Its ID.
    let id: String
    /// Its sender.
    let sender: UserId
    /// Its content object as JSON text.
    let content: String
    /// Its server timestamp in milliseconds.
    let timestamp: Int64
    /// Its event type.
    let type: String
    /// Its envelope members besides the common ones (`state_key`, `redacts`), as JSON text starting with a comma.
    let extra: String

    /// A text message.
    init(_ id: String, in room: RoomId, from sender: UserId = PresentationStore.alice, body: String, at timestamp: Int64 = 1_700_000_100_000) {
        self.init(id, in: room, from: sender, content: #"{"msgtype":"m.text","body":"\#(body)"}"#, at: timestamp)
    }

    /// A message with `content`.
    init(_ id: String, in room: RoomId, from sender: UserId, content: String, at timestamp: Int64) {
        self.init(id, in: room, from: sender, type: "m.room.message", extra: "", content: content, at: timestamp)
    }

    /// An event of `type` with `content` and the envelope members `extra`.
    init(_ id: String, in room: RoomId, from sender: UserId, type: String, extra: String, content: String, at timestamp: Int64) {
        self.room = room
        self.id = id
        self.sender = sender
        self.content = content
        self.timestamp = timestamp
        self.type = type
        self.extra = extra
    }

    /// A reaction (`m.annotation`) of `sender` with `key` to `target`.
    static func reaction(_ id: String, to target: String, key: String, in room: RoomId, from sender: UserId, at timestamp: Int64) -> TestMessage {
        TestMessage(
            id, in: room, from: sender, type: "m.reaction", extra: "",
            content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"\#(target)","key":"\#(key)"}}"#, at: timestamp)
    }

    /// A state event of `type` under `key`.
    static func state(_ id: String, type: String, key: String, in room: RoomId, content: String, at timestamp: Int64) -> TestMessage {
        TestMessage(id, in: room, from: PresentationStore.alice, type: type, extra: #","state_key":"\#(key)""#, content: content, at: timestamp)
    }

    /// A redaction of `target`, naming it both in the envelope and in the content as every room version reads it.
    static func redaction(_ id: String, of target: String, in room: RoomId, at timestamp: Int64) -> TestMessage {
        TestMessage(
            id, in: room, from: PresentationStore.alice, type: "m.room.redaction", extra: #","redacts":"\#(target)""#, content: #"{"redacts":"\#(target)"}"#,
            at: timestamp)
    }

    /// An edit (`m.replace`) of `target` to `body`.
    static func edit(_ id: String, of target: String, in room: RoomId, body: String, at timestamp: Int64) -> TestMessage {
        TestMessage(
            id, in: room, from: PresentationStore.alice,
            content: #"{"msgtype":"m.text","body":"* \#(body)","m.new_content":{"msgtype":"m.text","body":"\#(body)"},"m.relates_to":{"rel_type":"m.replace","event_id":"\#(target)"}}"#,
            at: timestamp)
    }

    /// The batch form DC merges.
    func batchEvent() throws -> BatchEvent {
        let json = #"{"event_id":"\#(id)","type":"\#(type)","sender":"\#(sender.rawValue)","origin_server_ts":\#(timestamp)\#(extra),"content":\#(content)}"#
        guard case .valid(let event, let raw) = try PresentationStore.event(json, in: room) else {
            throw PresentationStoreError.undecodable(id)
        }
        return BatchEvent(event, raw: raw.bytes)
    }
}

/// Why a fixture write failed.
enum PresentationStoreError: Error {
    /// A test event did not decode.
    case undecodable(String)
}

/// A sealing key source holding one fixed key.
final class PresentationKeys: SealingKeyProvider {
    /// The key.
    private let key = try! SealingKey(SecretBytes(Array(SHA256.hash(data: Data("fabric presentation tests".utf8)))))

    /// A source of the fixed key.
    init() {}

    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        .available(key)
    }
}

/// Stores member content as a page settlement would. Bind the room, user and content.
let writeSeenProfile: some StoreStatement<Parameters<RoomNid, UserNid, [UInt8]>> = SyncModule.statement(
    """
    INSERT OR REPLACE INTO member_profile_seen (room_nid, user_nid, content, event_nid, seen_commit)
    VALUES (?1, ?2, ?3, NULL, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
    """
)

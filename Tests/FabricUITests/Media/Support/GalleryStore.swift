import CryptoKit
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricRichText
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import Foundation

/// One owned account store with the production modules and DC's projections, written only through DC's
/// production writers: room state through `RoomStateIngest`, events through `TimelineMerge` as live sync commits,
/// as backward `/messages` pages into a gap, and with `RedactionCascade.settle` after every merge, which is how
/// the batch pipeline makes stored rows obey redactions (DC 8.7).
///
/// Views under test read it through its reader pool and listen to its writer's change feed, as they read an
/// owner's store in the app. Weaker oracle for what DC computes: the projections and the redaction cascade are
/// DC's own, checked against tuwunel by DC's suites; these tests check what the gallery makes of them.
///
/// The store is cloned from the process's account-store template (`StoreTemplates`), every function that touches it
/// runs on the global executor (`@concurrent`) and not on the main actor the UI tests share, and commits are stamped
/// with the manual time source's reading, never the real clock.
struct GalleryStore: Sendable {
    /// The account's user.
    static let me = GalleryIDs.user("me")
    /// The sender of the room's files.
    static let alice = GalleryIDs.user("alice")
    /// The account's key.
    static let account = GalleryIDs.account
    /// This device of the account.
    static let own = OwnDevice(user: me, device: try! DeviceId("GALLERY"), account: account)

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

    /// A new store under a scratch folder whose commits are stamped by `time`.
    @concurrent
    static func make(time: ManualTimeSource = ManualTimeSource()) async throws -> GalleryStore {
        let root = try TestScratch.newFolder(named: "gallery")
        let store = StoreLocation(root: FabricPaths(root: root), account: account)
        let modules = try AccountComposition.accountModules()
        _ = try await StoreTemplates.createAccountStore(store, modules: modules, creator: .app)
        let keys = GalleryKeys()
        let plaintext = GalleryNoPlaintext()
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
        return GalleryStore(store: store, writer: writer, feed: feed, readers: readers, time: time)
    }

    /// Joins `room` with the account and Alice.
    @concurrent
    func join(_ room: RoomId) async throws {
        let local = String(room.rawValue.dropFirst().prefix { $0 != ":" })
        var state = [
            try Self.event(#"{"event_id":"$\#(local)-create","type":"m.room.create","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"room_version":"11"}}"#, in: room)
        ]
        for (index, user) in [Self.me, Self.alice].enumerated() {
            state.append(
                try Self.event(
                    #"{"event_id":"$\#(local)-member\#(index)","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000000000,"content":{"membership":"join"}}"#,
                    in: room))
        }
        let delta = RoomDelta(
            room: room, section: .join,
            state: .after(StateBlock(events: state), scope: .complete(types: StateTypeSelection(types: .all, members: .complete))),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: Self.me)
        _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// Places `events` at the live end of `room` as one continuous live sync commit.
    @concurrent
    func sync(_ events: [GalleryEvent], in room: RoomId) async throws {
        try await merge(events, in: room, at: .liveEnd, edges: .sync(Self.edges), arrival: .liveSync) { txn throws(StoreFailure) in
            ContinuityEvidence.ofSync(Self.edges, eventCount: events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
        }
    }

    /// Places `events` at the live end as a limited sync timeline whose `prev_batch` is `prevBatch`, so the merge
    /// leaves a gap before them.
    @concurrent
    func syncLimited(_ events: [GalleryEvent], in room: RoomId, prevBatch: String) async throws {
        let edges = SyncTimelineEdges(
            limited: .limited, prevBatch: try PaginationToken(prevBatch), requestedLimit: try TimelineLimit(events.count), since: nil, epoch: 1)
        try await merge(events, in: room, at: .liveEnd, edges: .sync(edges), arrival: .liveSync) { txn throws(StoreFailure) in
            ContinuityEvidence.ofSync(edges, eventCount: events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
        }
    }

    /// Merges `events` (oldest first) into `gap` as a backward `/messages` page; `end` is the token of the next
    /// older page, absent when the page reached the room's start.
    @concurrent
    func fill(_ gap: GapID, with events: [GalleryEvent], in room: RoomId, end: String?) async throws {
        let token = try end.map { try PaginationToken($0) }
        try await merge(events, in: room, at: .gap(gap, .backward), edges: .page, arrival: .pagination) { _ throws(StoreFailure) in
            .paginationResponse(end: token, bound: .unbounded)
        }
    }

    /// Merges one batch of `room` and settles its redactions in the same transaction.
    @concurrent
    private func merge(
        _ events: [GalleryEvent], in room: RoomId, at site: MergeSite, edges: BatchEdges, arrival: Arrival,
        evidence: @escaping @Sendable (borrowing WriteTransaction) throws(StoreFailure) -> ContinuityEvidence
    ) async throws {
        let batch = try ServerOrderedBatch(room: room, events: try events.map { try $0.batchEvent(in: room) }, arrival: arrival, edges: edges)
        let origin = CommitOrigin.syncBatch(
            TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: 7, count: 32)))
        _ = try await writer.write(origin, context: context) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                let proof = try evidence(txn)
                switch try TimelineMerge.apply(batch, at: site, evidence: proof, in: &txn) {
                case .applied: break
                case .siteGone(let gap): throw .constraint(ConstraintName(kind: .storeInvariant, detail: "site \(gap) gone"))
                }
                _ = try RedactionCascade(eraser: NoStoredPayloads()).settle(
                    stored: batch.events.map(\.id), room: room, rules: KnownRoomVersion.v11.rules, in: &txn)
            }
        }
    }

    /// Releases the writer.
    @concurrent
    func release() async {
        await writer.release()
    }

    /// The continuity of every test sync: a continuous incremental response.
    static var edges: SyncTimelineEdges {
        SyncTimelineEdges(limited: .notLimited, prevBatch: nil, requestedLimit: GalleryIDs.generousLimit, since: GalleryIDs.syncToken, epoch: 1)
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

/// One event a test places in a room.
struct GalleryEvent: Sendable {
    /// Its ID without the `$`.
    let id: String
    /// Its outer type.
    let type: String
    /// Its sender.
    let sender: UserId
    /// Its content object as JSON text.
    let content: String
    /// Its server timestamp in milliseconds.
    let timestamp: Int64

    /// A text message.
    static func text(_ id: String, at timestamp: Int64) -> GalleryEvent {
        GalleryEvent(
            id: id, type: "m.room.message", sender: GalleryStore.alice, content: #"{"msgtype":"m.text","body":"message \#(id)"}"#,
            timestamp: timestamp)
    }

    /// A file message of `kind` (`m.image`, `m.video`, `m.audio` or `m.file`) whose bytes are at `mxc://example.org/<id>`.
    static func file(_ id: String, kind: String = "m.file", at timestamp: Int64) -> GalleryEvent {
        let content =
            #"{"msgtype":"\#(kind)","body":"\#(id).bin","filename":"\#(id).bin","url":"mxc://example.org/\#(id)","info":{"mimetype":"application/octet-stream","size":64}}"#
        return GalleryEvent(id: id, type: "m.room.message", sender: GalleryStore.alice, content: content, timestamp: timestamp)
    }

    /// A media message with `content` members after `msgtype` and `body`, for shapes the other builders do not make.
    static func media(_ id: String, kind: String, members: String, at timestamp: Int64) -> GalleryEvent {
        GalleryEvent(
            id: id, type: "m.room.message", sender: GalleryStore.alice, content: #"{"msgtype":"\#(kind)","body":"\#(id)"\#(members)}"#,
            timestamp: timestamp)
    }

    /// One image, video, audio clip, file and sticker, in that order, one second apart.
    static func oneOfEachKind() -> [GalleryEvent] {
        let sticker = GalleryEvent(
            id: "sticker", type: "m.sticker", sender: GalleryStore.alice,
            content: #"{"body":"wave","url":"mxc://example.org/sticker","info":{"mimetype":"image/png","size":10}}"#, timestamp: 1_700_000_105_000)
        return [
            .file("image", kind: "m.image", at: 1_700_000_101_000), .file("video", kind: "m.video", at: 1_700_000_102_000),
            .file("audio", kind: "m.audio", at: 1_700_000_103_000), .file("file", kind: "m.file", at: 1_700_000_104_000), sticker,
        ]
    }

    /// Five messages that exercise the thumbnail policy: a large image with a sender thumbnail, a small image
    /// without one, and a video, an audio clip and a file without one.
    static func thumbnailCases() -> [GalleryEvent] {
        [
            .media(
                "thumbnailed", kind: "m.image",
                members: #","url":"mxc://example.org/big","info":{"size":9000000,"thumbnail_url":"mxc://example.org/small"}"#,
                at: 1_700_000_101_000),
            .media("plain", kind: "m.image", members: #","url":"mxc://example.org/plain","info":{"size":64}"#, at: 1_700_000_102_000),
            .media("clip", kind: "m.video", members: #","url":"mxc://example.org/clip""#, at: 1_700_000_103_000),
            .media("song", kind: "m.audio", members: #","url":"mxc://example.org/song""#, at: 1_700_000_104_000),
            .media("paper", kind: "m.file", members: #","url":"mxc://example.org/paper""#, at: 1_700_000_105_000),
            .media(
                "leaflet", kind: "m.file", members: #","url":"mxc://example.org/leaflet","info":{"size":9000000,"thumbnail_url":"mxc://example.org/leaflet-small"}"#,
                at: 1_700_000_106_000),
        ]
    }

    /// An image message `id` whose thumbnail is the separate content `<id>-thumb`.
    static func withThumbnail(_ id: String, at timestamp: Int64) -> GalleryEvent {
        .media(
            id, kind: "m.image", members: #","url":"mxc://example.org/\#(id)","info":{"thumbnail_url":"mxc://example.org/\#(id)-thumb"}"#,
            at: timestamp)
    }

    /// A file message that names no source and one whose attachment uses an algorithm Fabric does not support.
    static func unusableSources() -> [GalleryEvent] {
        let unsupported =
            #","file":{"url":"mxc://example.org/enc","key":{"kty":"oct","key_ops":["encrypt","decrypt"],"alg":"A128CTR","k":"AAAA","ext":true},"iv":"AAAA","hashes":{"sha256":"AAAA"},"v":"v2"}"#
        return [
            .media("sourceless", kind: "m.file", members: "", at: 1_700_000_101_000),
            .media("exotic", kind: "m.file", members: unsupported, at: 1_700_000_102_000),
        ]
    }

    /// An `m.room.redaction` of `target` (room version 11 carries `redacts` in the content).
    static func redaction(_ id: String, of target: String, at timestamp: Int64) -> GalleryEvent {
        GalleryEvent(
            id: id, type: "m.room.redaction", sender: GalleryStore.alice, content: #"{"redacts":"$\#(target)"}"#, timestamp: timestamp)
    }

    /// The batch form DC merges.
    func batchEvent(in room: RoomId) throws -> BatchEvent {
        let json = #"{"event_id":"$\#(id)","type":"\#(type)","sender":"\#(sender.rawValue)","origin_server_ts":\#(timestamp),"content":\#(content)}"#
        guard case .valid(let event, let raw) = try GalleryStore.event(json, in: room) else {
            throw GalleryStoreError.undecodable(id)
        }
        return BatchEvent(event, raw: raw.bytes)
    }
}

/// Why a fixture write failed.
enum GalleryStoreError: Error {
    /// A test event did not decode.
    case undecodable(String)
}

/// Identifiers and constants of the gallery fixtures; a literal that does not parse is a broken test.
enum GalleryIDs {
    /// The account key.
    static let account: AccountKey = {
        do {
            return try AccountKey("0123456789abcdef0123456789abcdef")
        } catch {
            preconditionFailure("the test account key is valid")
        }
    }()

    /// The user `@<name>:example.org`.
    static func user(_ name: String) -> UserId {
        do {
            return try UserId("@\(name):example.org")
        } catch {
            preconditionFailure("test user names are valid: \(name)")
        }
    }

    /// The room `!<name>:example.org`.
    static func room(_ name: String) -> RoomId {
        do {
            return try RoomId("!\(name):example.org")
        } catch {
            preconditionFailure("test room names are valid: \(name)")
        }
    }

    /// The event `$<name>`.
    static func event(_ name: String) -> EventId {
        do {
            return try EventId("$\(name)")
        } catch {
            preconditionFailure("test event names are valid: \(name)")
        }
    }

    /// A sync request limit larger than any test batch.
    static var generousLimit: TimelineLimit {
        do {
            return try TimelineLimit(1_000)
        } catch {
            preconditionFailure("1,000 is a valid timeline limit")
        }
    }

    /// The `since` token of every test sync.
    static var syncToken: SyncToken {
        do {
            return try SyncToken("s0")
        } catch {
            preconditionFailure("s0 is a valid sync token")
        }
    }
}

/// Decrypted payloads: none, every test event is clear.
final class GalleryNoPlaintext: RelationPlaintextSource {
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
final class GalleryKeys: SealingKeyProvider {
    /// The key.
    private let key: SealingKey

    /// A source of the fixed key.
    init() {
        do {
            key = try SealingKey(SecretBytes(Array(SHA256.hash(data: Data("fabric gallery tests".utf8)))))
        } catch {
            preconditionFailure("a 32-byte digest is a sealing key")
        }
    }

    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        .available(key)
    }
}

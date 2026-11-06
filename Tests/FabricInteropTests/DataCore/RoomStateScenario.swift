import CryptoKit
import FabricTestScratch
import Foundation

import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestTime

/// The tuwunel side of the room-state differential test (DC 20.2 "Sync engine, state model"): Alice's raw
/// `/sync` responses, read through FabricProtocol's sync views and applied by `RoomStateIngest` to an account
/// store, are compared with tuwunel's own `GET /rooms/{roomId}/state`.
///
/// Bob changes the room through raw state requests and nio; Alice's syncs are raw HTTP with her token, so the
/// only Fabric code under test is the state model (the normaliser of W6.1 is replaced by `RoomDeltaReading`,
/// which takes the room's section as the response has it).
struct RoomStateScenario {
    /// The server.
    let instance: TuwunelInstance
    /// The account whose store is under test.
    let alice: TestAccount
    /// The user who changes the room.
    let bob: TestAccount
    /// The room.
    let room: RoomId

    /// Sets a state event as Bob and returns its event ID.
    @discardableResult
    func putState(_ type: String, stateKey: String = "", content: JSONValue) async throws -> EventId {
        let path = "/_matrix/client/v3/rooms/\(Self.segment(room.rawValue))/state/\(Self.segment(type))/\(Self.segment(stateKey))"
        return try await instance.request(RawAdminRequest(method: .put, path: path, body: content), as: bob)
            .requiring(status: 200..<300, path: path).document().root.decode(EventId.self, at: "event_id")
    }

    /// Joins the room as Alice.
    func joinAsAlice() async throws {
        let path = "/_matrix/client/v3/rooms/\(Self.segment(room.rawValue))/join"
        _ = try await instance.request(RawAdminRequest(method: .post, path: path, body: [:]), as: alice).requiring(status: 200..<300, path: path)
    }

    /// One `/sync` as Alice without lazy loading: from `since` when given, with `state_after` when asked.
    func sync(since: String?, stateAfter: StateAfterRequest) async throws -> SyncReading {
        var query = ["timeout": "0", "filter": #"{"room":{"timeline":{"limit":50},"state":{"lazy_load_members":false}}}"#]
        if let since {
            query["since"] = since
        }
        if case .requested = stateAfter {
            query["use_state_after"] = "true"
        }
        let path = "/_matrix/client/v3/sync"
        let body = try await instance.request(RawAdminRequest(method: .get, path: path, query: query), as: alice)
            .requiring(status: 200..<300, path: path).body
        return try SyncReading(body: Array(body), room: room, scope: since == nil ? .complete(types: StateTypeSelection(types: .all, members: .complete)) : .delta)
    }

    /// tuwunel's current state of the room as `type|state_key -> event_id`, sorted.
    func serverState() async throws -> [String] {
        let path = "/_matrix/client/v3/rooms/\(Self.segment(room.rawValue))/state"
        let document = try await instance.request(RawAdminRequest(method: .get, path: path), as: alice)
            .requiring(status: 200..<300, path: path).document()
        return try document.root.elements().map { event in
            "\(try event.decode(String.self, at: "type"))|\(try event.decode(String.self, at: "state_key")) -> \(try event.decode(String.self, at: "event_id"))"
        }.sorted()
    }

    /// One percent-encoded path segment.
    private static func segment(_ text: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }
}

/// Whether a sync asks for `state_after`.
enum StateAfterRequest {
    /// `use_state_after=true`.
    case requested
    /// Legacy `state` only.
    case legacy
}

/// A sync response's `next_batch` and the test room's delta.
struct SyncReading {
    /// `next_batch`.
    let nextBatch: String
    /// The room's delta.
    let delta: RoomDelta
    /// Whether the room carried `state_after`.
    let usedStateAfter: Bool

    /// Reads `body` through `JSONStreamReader` and the typed section views, as the sync engine will.
    init(body: [UInt8], room: RoomId, scope: SnapshotScope) throws {
        let reader = try JSONStreamReader(body: .memory(body), layout: .syncResponse)
        var items = reader.items()
        var next: String?
        var joined: JoinedRoomView?
        while let item = try items.next() {
            switch SyncSectionView(item) {
            case .nextBatch(let token): next = token.rawValue
            case .room(let section) where section.room == room:
                if case .joined(let view) = section.body {
                    joined = view
                }
            default: continue
            }
        }
        guard let next, let joined else {
            throw HarnessFailure.malformed(what: "sync response", reason: "no next_batch or no joined room \(room.rawValue)")
        }
        nextBatch = next
        let state: RoomStateUpdate
        switch (joined.state.stateAfter, joined.state.legacyState) {
        case (.some(.inline(let events)), _):
            state = .after(StateBlock(events: events), scope: scope)
            usedStateAfter = true
        case (.none, .some(.inline(let events))):
            state = .beforeThenTimeline(StateBlock(events: events), scope: scope)
            usedStateAfter = false
        case (.none, .none):
            state = .beforeThenTimeline(StateBlock(events: []), scope: scope)
            usedStateAfter = false
        case (.some(.partitioned), _), (.none, .some(.partitioned)):
            throw HarnessFailure.malformed(what: "sync response", reason: "unexpectedly partitioned state")
        }
        delta = RoomDelta(
            room: room, section: .join, state: state,
            timeline: TimelineBatch(events: joined.timeline.events, limited: joined.timeline.limited, prevBatch: nil, requestedLimit: try TimelineLimit(50)),
            receipts: [], accountData: [], hints: joined.hints)
    }
}

/// An account store of DC's modules in a folder of the test's scratch scope, with its writer and readers.
struct InteropAccountStore {
    /// The writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The clocks that stamp the store's commits; nothing advances them.
    let time: ManualTimeSource

    /// A new store.
    static func make() async throws -> InteropAccountStore {
        let folder = try TestScratch.newFolder(named: "roomstate")
        let store = StoreLocation(root: FabricPaths(root: folder), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let modules = try AccountSchema.dataCoreModuleSet()
        let keys = InteropKeys()
        _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let lease = try await FileLeaseAcquirer(modules: modules, build: BuildIdentity.buildNumber).acquire(store, as: .app, wait: .immediate)
        return InteropAccountStore(
            writer: try FencedWriter(store: store, lease: lease, registry: .empty, sealing: keys, feed: ChangeFeed()),
            readers: try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: keys), time: ManualTimeSource())
    }

    /// Runs `body` in one commit.
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        let now = time.timeSource.continuousNow
        return try await writer.write(.commandImport(TraceID.random()), context: CommitContext(attention: .none, now: now, receivedAt: now), body).value
    }

    /// The room's state rows as `type|state_key -> event_id`, sorted, and the rows whose content reads as
    /// absent.
    func stateRows(_ room: RoomId) async throws -> StoredState {
        try await readers.read { txn throws(StoreFailure) in
            let rows = try txn.query(InteropStateRows.byRoom, room.rawValue)
            return StoredState(
                keys: rows.map(\.key).sorted(), invalid: rows.filter { $0.validity == .invalidTreatedAbsent }.map(\.key).sorted())
        }.value
    }
}

/// A store's state map in the oracle's format.
struct StoredState: Sendable {
    /// Every key with its event.
    let keys: [String]
    /// The keys whose content is invalid.
    let invalid: [String]
}

/// A fixed sealing key.
final class InteropKeys: SealingKeyProvider {
    /// The key.
    private let key: SealingKey

    /// SHA-256 of a constant.
    init() {
        let bytes = Array(SHA256.hash(data: Data("fabric room state interop".utf8)))
        guard let key = try? SealingKey(SecretBytes(bytes)) else {
            preconditionFailure("a SHA-256 digest is 32 bytes")
        }
        self.key = key
    }

    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        .available(key)
    }
}

/// Reads a room's state rows with their event IDs.
enum InteropStateRows: StoreQuery {
    /// By room ID.
    case byRoom

    /// The room ID.
    typealias Bindings = String
    /// One row.
    typealias Row = InteropStateRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT s.type, s.state_key, e.event_id, s.validity FROM room_state AS s JOIN event_ref AS e ON e.event_nid = s.event_nid
        JOIN room_ref AS r ON r.room_nid = s.room_nid WHERE r.room_id = ?
        """
    }
    /// The sync module.
    var module: SchemaModuleID { SyncModule.id }
}

/// One state row.
struct InteropStateRow: Sendable, SQLRowDecodable {
    /// `type|state_key -> event_id`.
    let key: String
    /// The stored validity.
    let validity: FabricStore.StateContentValidity

    /// Decodes the row.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = "\(try row.text(0))|\(try row.text(1)) -> \(try row.text(2))"
        validity = try row.code(FabricStore.StateContentValidity.self, 3)
    }
}

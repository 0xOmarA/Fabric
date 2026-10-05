import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import Foundation

/// `SpaceHierarchyCache` wired to the real coordinator of a `NetFixture` (URLSession through the fault proxy to
/// tuwunel) and to a fresh account store of DC's modules, plus the raw server requests that build space trees
/// and read tuwunel's own answers, which are the oracle.
struct HierarchyFixture {
    /// The server, proxy and coordinator.
    let net: NetFixture
    /// A second user, who owns the subspace Alice never joins.
    let bob: TestAccount
    /// The store's writer.
    let writer: FencedWriter
    /// The store's readers.
    let readers: ReaderPool
    /// The cache under test.
    let cache: SpaceHierarchyCache

    /// Runs `body` with a fresh server, coordinator and store; pages hold `pageSize` rooms.
    static func with(suite: String, pageSize: Int64, body: @Sendable (HierarchyFixture) async throws -> Void) async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: suite)) { net in
            let bob = try await net.instance.registerUser(prefix: "bob")
            let store = try await HierarchyStore.make()
            let cache = SpaceHierarchyCache(
                sender: net.coordinator, account: net.account, writer: store.writer, readers: store.readers,
                pageSize: try SpaceHierarchyPageSize(pageSize))
            try await body(HierarchyFixture(net: net, bob: bob, writer: store.writer, readers: store.readers, cache: cache))
        }
    }

    /// Creates a public space as `account` and returns its ID.
    func createSpace(_ name: String, as account: TestAccount) async throws -> RoomId {
        try await createRoom(
            ["name": .string(name), "preset": "public_chat", "creation_content": ["type": "m.space"]], as: account)
    }

    /// Creates a public room as `account` and returns its ID.
    func createRoom(_ name: String, as account: TestAccount) async throws -> RoomId {
        try await createRoom(["name": .string(name), "preset": "public_chat"], as: account)
    }

    /// Lists `child` in `space` as `account` with the server as `via`.
    func addChild(_ child: RoomId, to space: RoomId, as account: TestAccount) async throws {
        let path = "/_matrix/client/v3/rooms/\(Self.segment(space.rawValue))/state/m.space.child/\(Self.segment(child.rawValue))"
        let via = JSONValue.string(account.userID.server.rawValue)
        _ = try await net.instance.request(RawAdminRequest(method: .put, path: path, body: ["via": [via]]), as: account)
            .requiring(status: 200..<300, path: path)
    }

    /// tuwunel's whole hierarchy of `space` as Alice sees it, in server order, read in one raw request.
    func serverHierarchy(of space: RoomId) async throws -> [RoomId] {
        let path = "/_matrix/client/v1/rooms/\(Self.segment(space.rawValue))/hierarchy"
        let document = try await net.instance.request(RawAdminRequest(method: .get, path: path, query: ["limit": "100"]), as: net.alice)
            .requiring(status: 200..<300, path: path).document()
        return try document.root.member("rooms").elements().map { try $0.decode(RoomId.self, at: "room_id") }
    }

    /// The cached pages of `space` as stored: page number, decoded room IDs and `next_batch` of each row.
    func storedPages(of space: RoomId) async throws -> [StoredHierarchyPage] {
        let rows = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(HierarchyTestPages.ofSpace, space) }.value
        return try rows.map { row in
            let root = try JSONDocument.parse(row.body).root
            return StoredHierarchyPage(
                number: row.page, rooms: try root.member("rooms").elements().map { try $0.decode(RoomId.self, at: "room_id") },
                nextBatch: try root.decodeOptional(String.self, at: "next_batch"))
        }
    }

    /// Opens `space`, then loads pages until the last one has no `next_batch`, at most `limit` more times.
    func openAndLoadAll(_ space: RoomId, limit: Int) async throws -> SpaceHierarchyPages {
        var pages = try await cache.open(space, trace: .random())
        for _ in 0..<limit {
            guard case .more = pages.continuation else {
                break
            }
            pages = try await cache.loadMore(space, trace: .random())
        }
        return pages
    }

    /// Advances the store's commit counter by `commits`, in one commit that itself counts once: the counter
    /// moves by `commits - 1` inside the transaction and by one when it commits.
    func advanceCommits(by commits: Int64) async throws {
        let now = ContinuousClock.now
        _ = try await writer.write(.commandImport(TraceID.random()), context: CommitContext(attention: .none, now: now, receivedAt: now)) {
            txn throws(StoreFailure) in
            try txn.execute(HierarchyTestCommitBump.by, commits - 1, effect: .bookkeeping)
        }
    }

    /// The `/hierarchy` requests the proxy has answered, oldest first, as their statuses, once it has finished
    /// each of them.
    func hierarchyStatuses() async throws -> [Int?] {
        try await net.proxy.finishedLog { $0.path.contains("/hierarchy") }.map(\.status)
    }

    /// Creates a room with `body` as `account`.
    private func createRoom(_ body: JSONValue, as account: TestAccount) async throws -> RoomId {
        let response = try await net.instance.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: body), as: account)
            .requiring(status: 200..<300, path: "createRoom")
        return try RoomId(try response.document().root.decode(String.self, at: "room_id"))
    }

    /// One percent-encoded path segment.
    private static func segment(_ text: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }
}

/// One cached row as the tests read it.
struct StoredHierarchyPage: Equatable {
    /// The page number.
    let number: Int64
    /// The rooms the stored body lists.
    let rooms: [RoomId]
    /// The stored body's `next_batch`.
    let nextBatch: String?
}

/// A fresh account store of DC's modules with no projections registered (the cache feeds none).
private struct HierarchyStore {
    /// The writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool

    /// Creates the store in a temporary folder and acquires it as the app.
    static func make() async throws -> HierarchyStore {
        let folder = FileManager.default.temporaryDirectory.appending(path: "fabric-hierarchy-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = StoreLocation(root: FabricPaths(root: folder), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let modules = try AccountSchema.dataCoreModuleSet()
        _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let secrets = EphemeralSecretStore()
        try secrets.provisionSealingKey(.sealingKey, seed: 11)
        let keys = secrets.sealingKeyProvider(for: .sealingKey)
        let lease = try await FileLeaseAcquirer(modules: modules, build: BuildIdentity.buildNumber).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: keys, feed: ChangeFeed())
        return HierarchyStore(writer: writer, readers: try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: keys))
    }
}

/// Reads the cached rows of one space, first page first.
private enum HierarchyTestPages: StoreQuery {
    /// By space.
    case ofSpace

    /// The space.
    typealias Bindings = RoomId
    /// One row.
    typealias Row = HierarchyTestRow

    /// The SQL.
    var sql: StaticString { "SELECT page, body FROM space_hierarchy_cache WHERE space_room_id = ? ORDER BY page" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One cached row's number and bytes.
private struct HierarchyTestRow: Sendable, SQLRowDecodable {
    /// The page number.
    let page: Int64
    /// The stored bytes.
    let body: [UInt8]

    /// Decodes `page, body`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        page = try row.int64(0)
        body = try row.blob(1)
    }
}

/// Moves the commit counter forward, standing in for thousands of unrelated commits.
private enum HierarchyTestCommitBump: StoreStatement {
    /// By a number of commits.
    case by

    /// The number.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "UPDATE store_meta SET commit_seq = commit_seq + ? WHERE id = 1" }
    /// FabricStore's counter.
    var module: SchemaModuleID { .core }
}

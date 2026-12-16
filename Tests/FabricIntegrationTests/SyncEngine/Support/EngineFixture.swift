import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNet
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import Foundation

/// Alice's account store against tuwunel through the fault proxy, with everything the sync engine's owner wires:
/// DC's modules, FabricAccount's `account` and FabricE2EE's `e2ee`, DC's projections over EI's decrypted payloads,
/// the intent kinds the applier creates work through (repairs, refreshes, sender lookups, EI's queries and key
/// requests), EI's ingest with DC's stored-event source, and an Olm account for Alice's device.
///
/// The engine runs on the real coordinator, which reaches tuwunel through the proxy on the fixture's test clocks,
/// so tests withhold, black-hole, throttle and rewrite answers and move time as the network tests do.
struct EngineFixture: Sendable {
    /// The server, proxy and coordinator.
    let net: NetFixture
    /// Alice's store.
    let store: StoreLocation
    /// The store's modules.
    let modules: SchemaModuleSet
    /// The store's sealing key.
    let keys: TestSealingKey

    /// Runs `body` against a fresh server and store, the proxy showing the server to Fabric as `face`.
    ///
    /// Scenarios run side by side with every other test of the process: crash points are armed only in the scope of
    /// the task that arms them (`CrashPoints.withRules`), so no engine of another test ever reaches them.
    static func with(
        proxyClock: ProxyClock = .real, face: ServerFace = .asIs, spill: SpillHandling = .memoryOnly,
        schema: EngineSchema = .syncAndCrypto, body: @Sendable (EngineFixture) async throws -> Void
    ) async throws {
        try await NetFixture.with(proxyClock: proxyClock, face: face, spill: try spill.location()) { net in
            let fixture = try Self.make(net: net, root: try spill.root(), schema: schema)
            try await body(fixture)
        }
    }

    /// Creates the store.
    private static func make(net: NetFixture, root: URL, schema: EngineSchema) throws -> EngineFixture {
        let store = StoreLocation(root: FabricPaths(root: root), account: net.account)
        let modules = try schema.modules()
        _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        return EngineFixture(net: net, store: store, modules: modules, keys: TestSealingKey())
    }

    /// Acquires ownership as the app and builds the owner's parts; the first acquisition also writes the identity
    /// binding and Alice's Olm account. Every waiting encrypted event counts as a notification candidate, Alice's
    /// membership at every event is unknown and a transaction decrypts the production number of waiting events inline,
    /// unless the test passes its own `relevance`, `membership` and `inline` budget.
    func acquire(
        relevance: any NotificationRelevance = NotifyingRelevance(), membership: any EventMembershipSource = UnknownMembershipAtEvent(),
        inline: DecryptionBudget = .standard
    ) async throws -> EngineOwner {
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let owner = try EngineOwner.make(fixture: self, lease: lease, relevance: relevance, membership: membership, inline: inline)
        try await owner.prepareIdentity()
        return owner
    }

    /// Alice's user.
    var alice: UserId { net.alice.userID }

    /// Merges one edit into the latest server document and sends it once through Alice's coordinator.
    func writeSharedDocument(_ edit: SharedDocumentEdit) async throws {
        let editor = SharedDocumentEditor(account: alice, accountKey: net.account, sender: net.coordinator)
        let keyed = try KeyedDocumentEdit(edit)
        let latest = try await editor.fetchLatest(keyed.key, trace: .random())
        guard case .write(let write) = SharedDocumentMerge.merge(keyed, onto: latest, policy: .waitForUser) else {
            throw HarnessFailure.malformed(what: "shared document edit", reason: "no write after the merge")
        }
        try await editor.put(write, to: keyed.key, trace: .random())
    }

    /// Creates a room as Alice directly on the server.
    func createRoom(name: String, encrypted: Bool = false, invite: [UserId] = []) async throws -> RoomId {
        var body: JSONValue = ["name": .string(name), "invite": .array(invite.map { .string($0.rawValue) })]
        if encrypted, case .object(var object) = body {
            object = JSONObject(
                members: object.members + [
                    JSONObject.Member(
                        key: "initial_state", value: [["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2"]]])
                ])
            body = .object(object)
        }
        let response = try await net.server.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: body), as: net.alice)
            .requiring(status: 200..<300, path: "createRoom")
        return try RoomId(try response.document().root.decode(String.self, at: "room_id"))
    }

    /// Sends a text as Alice directly on the server.
    @discardableResult
    func send(_ text: String, to room: RoomId) async throws -> EventId {
        try EventId(try await net.sendText(text, to: room))
    }

    /// Sends a state event as Alice directly on the server.
    @discardableResult
    func sendState(_ type: String, key: String = "", content: JSONValue, to room: RoomId) async throws -> EventId {
        let response = try await net.server.request(
            RawAdminRequest(method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/\(type)/\(key)", body: content), as: net.alice
        ).requiring(status: 200..<300, path: "state")
        return try EventId(try response.document().root.decode(String.self, at: "event_id"))
    }

    /// Registers another user and starts a nio peer for them.
    func peer(_ prefix: String) async throws -> NioPeer {
        try await NioPeer.start(account: try await net.server.registerUser(prefix: prefix), homeserver: net.server.serverURL)
    }

    /// The server's own order of `room`'s events, oldest first, paged with `/messages` as Alice.
    func serverOrder(of room: RoomId) async throws -> [String] {
        var collected: [String] = []
        var from: String?
        repeat {
            var query = ["dir": "b", "limit": "100"]
            if let from {
                query["from"] = from
            }
            let response = try await net.server.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/messages", query: query), as: net.alice
            ).requiring(status: 200..<300, path: "messages")
            let root = try response.document().root
            collected += try root.member("chunk").elements().map { try $0.decode(String.self, at: "event_id") }
            from = try root.decodeIfPresent(String.self, at: "end")
        } while from != nil
        return collected.reversed()
    }

    /// The `/sync` requests carrying `since` the proxy saw for Alice.
    func continuations() async throws -> Int {
        try await net.proxy.counters().sync(token: net.alice.accessToken, since: .present)?.total ?? 0
    }

    /// The `/sync` requests without `since` the proxy saw for Alice.
    func initialRequests() async throws -> Int {
        try await net.proxy.counters().sync(token: net.alice.accessToken, since: .absent)?.total ?? 0
    }
}

/// Which schema modules the fixture's store holds.
enum EngineSchema: Sendable {
    /// DC's modules, FabricAccount's `account` and FabricE2EE's `e2ee`: what the engine and EI write.
    case syncAndCrypto
    /// Every module of the production account store (`AccountComposition.accountModules()`), for tests of work that
    /// the runtime composes over the other subsystems' tables too (DC 16's compaction participants read the call
    /// history and the notification ledger).
    case production

    /// The module set.
    func modules() throws -> SchemaModuleSet {
        switch self {
        case .syncAndCrypto: try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [AccountModule.self, E2EEModule.self])
        case .production: try AccountComposition.accountModules()
        }
    }
}

/// Whether the coordinator spills large `/sync` bodies, and where the store lives.
enum SpillHandling: Sendable {
    /// Every body in memory; the store in a scratch folder.
    case memoryOnly
    /// Bodies above 4 MiB spill to the account's `staging/spill/sync.json` under the store's root.
    case accounts
    /// Every body in memory; the store under this root (a small disk image for disk-full tests).
    case memoryOnlyUnder(URL)

    /// The coordinator's spill location.
    func location() throws -> SpillLocation {
        switch self {
        case .memoryOnly, .memoryOnlyUnder: .memoryOnly
        case .accounts: .accounts(FabricPaths(root: try root()))
        }
    }

    /// The store's root folder, one per test.
    func root() throws -> URL {
        switch self {
        case .memoryOnly, .accounts: try TestScratch.folder().appending(path: "fabric-root", directoryHint: .isDirectory)
        case .memoryOnlyUnder(let root): root
        }
    }
}

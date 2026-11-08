import FabricAPI
import FabricCore
import FabricJSON
import FabricNotify
import FabricProtocol
import FabricRichText
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricTestTime
import FabricVoIP
import FabricWork
import Foundation

/// Quarantine and notification gap fill against tuwunel with PN's ledger on top (DC 6.9, 7.3, 7.4; PN 1.7.7): Alice's
/// account store with DC's projections, the call state and `NotificationLedger`, her sync responses applied by
/// `SyncDriver` (which quarantines the rooms its hook names), and DC's notification gap fill over the real coordinator
/// finding its work through `LedgerGapFillWorkSource`. Gap-fill intents are created by draining `NotifyWorkJob`, as
/// the runtime's job runner does. Bob is a nio peer who writes the rooms' history; Alice's second device, also nio,
/// reads it.
struct LedgerHistoryFixture: Sendable {
    /// The server, proxy and coordinator.
    let net: NetFixture
    /// Bob's nio peer.
    let bob: NioPeer
    /// Alice's second device, a nio peer.
    let aliceElsewhere: NioPeer
    /// The writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The change feed.
    let feed: ChangeFeed
    /// The registered intent kinds.
    let kinds: IntentKindRegistry
    /// Alice's sync, applied to the store.
    let syncer: SyncDriver

    /// Runs `body` with a fresh server, peers and store.
    static func with(body: @Sendable (LedgerHistoryFixture) async throws -> Void) async throws {
        try await NetFixture.with { net in
            let bob = try await NioPeer.start(account: try await net.server.registerUser(prefix: "bob"), homeserver: net.server.serverURL)
            let elsewhere: NioPeer
            do {
                elsewhere = try await NioPeer.start(account: try await secondDevice(of: net), homeserver: net.server.serverURL)
            } catch {
                await bob.stop()
                throw error
            }
            do {
                try await body(try await make(net: net, bob: bob, elsewhere: elsewhere))
            } catch {
                await bob.stop()
                await elsewhere.stop()
                throw error
            }
            await bob.stop()
            await elsewhere.stop()
        }
    }

    /// Builds the store and the parts.
    private static func make(net: NetFixture, bob: NioPeer, elsewhere: NioPeer) async throws -> LedgerHistoryFixture {
        let store = StoreLocation(root: FabricPaths(root: try TestScratch.newFolder(named: "ledger-history")), account: net.account)
        let modules = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [VoIPModule.self, NotifyModule.self])
        _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let secrets = EphemeralSecretStore()
        try secrets.provisionSealingKey(.sealingKey, seed: 11)
        let keys = secrets.sealingKeyProvider(for: .sealingKey)
        let lease = try await FileLeaseAcquirer(modules: modules, build: BuildIdentity.buildNumber).acquire(store, as: .app, wait: .immediate)
        let me = net.alice.userID
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "spoiler, hidden", quote: "quote", codeBlock: "code block", listItem: "list item")
        let ledger = NotificationLedger(
            configuration: LedgerConfiguration(
                account: me, accountKey: net.account, plaintext: NoDecryptedPayloads(), authenticity: NoMessageAuthenticity(),
                homeserverClock: UnknownHomeserverClock(), vocabulary: words))
        let projections: [any Projection] = [
            RelationsIndex(ownUser: me, plaintext: NoDecryptedPayloads()), RoomSummary(ownUser: me, plaintext: NoDecryptedPayloads(), previewWords: words),
            UnreadCounts(account: me, plaintext: NoDecryptedPayloads()), RoomListOrder(), SpaceGraph(),
            CallStateProjection(ownUser: me, plaintext: NoDecryptedCallPayloads()), ledger,
        ]
        let feed = ChangeFeed()
        ScenarioAudit.register(store: store, sealing: keys, projections: projections)
        let writer = try FencedWriter(store: store, lease: lease, registry: try ProjectionRegistry(projections), sealing: keys, feed: feed)
        let readers = try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: keys)
        let settlement = FetchedEventSettlement(account: me, payloads: NoStoredPayloads())
        let steps = StateSnapshotSteps(sender: net.coordinator, account: net.account, readers: readers, paths: store.paths, ingest: RoomStateIngest(account: me))
        var kinds = IntentKindRegistry()
        try kinds.register(RepairRoomKind(steps: steps, account: me, projections: projections))
        try kinds.register(RefreshRoomStateKind(steps: steps))
        let anomalies = RoomAnomalies(kinds: kinds)
        let exchange = PageExchange(sender: net.coordinator, account: net.account, writer: writer, settlement: settlement, anomalies: anomalies, time: net.clocks.timeSource)
        try kinds.register(NotificationGapFillKind(exchange: exchange, readers: readers, work: LedgerGapFillWorkSource(), throttle: GapFillThrottle()))
        return LedgerHistoryFixture(
            net: net, bob: bob, aliceElsewhere: elsewhere, writer: writer, readers: readers, feed: feed, kinds: kinds,
            syncer: SyncDriver(net: net, writer: writer, quarantine: QuarantineWrite(account: me, anomalies: anomalies)))
    }

    /// Alice's user ID.
    var alice: UserId { net.alice.userID }

    /// A room Alice created, which Bob joined.
    func sharedRoom(name: String) async throws -> RoomId {
        let room = try await net.createRoom(name: name)
        _ = try await net.server.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(room.rawValue)/invite", body: ["user_id": .string(bob.account.userID.rawValue)]),
            as: net.alice
        ).requiring(status: 200..<300, path: "invite")
        try await bob.join(room)
        return room
    }

    /// Bob sends `count` messages `<prefix> 0` to `<prefix> count-1`; returns their IDs in send order.
    @discardableResult
    func bobSends(_ count: Int, prefix: String, in room: RoomId) async throws -> [EventId] {
        var sent: [EventId] = []
        for index in 0..<count {
            sent.append(try await bob.sendText("\(prefix) \(index)", to: room))
        }
        return sent
    }

    /// Bob's mention of Alice, which the spec's `.m.rule.is_user_mention` highlights.
    func bobMentionsAlice(in room: RoomId) async throws -> EventId {
        let result = try await bob.peer.send(
            "send_event",
            [
                "room": .string(room.rawValue), "type": "m.room.message",
                "content": ["msgtype": "m.text", "body": "Alice, look", "m.mentions": ["user_ids": [.string(alice.rawValue)]]],
            ])
        return try EventId(try result.decode(String.self, at: "event_id"))
    }

    /// Posts the `m.read` receipt of Alice's second device on `event`.
    func readElsewhere(_ event: EventId, in room: RoomId) async throws {
        let result = try await aliceElsewhere.peer.send(
            "raw_request",
            ["method": "POST", "path": .string("/_matrix/client/v3/rooms/\(room.rawValue)/receipt/m.read/\(event.rawValue)"), "body": [:]])
        guard (200..<300).contains(try result.decode(Int.self, at: "status")) else {
            throw HarnessFailure.malformed(what: "receipt", reason: "refused")
        }
    }

    /// Every event of `room` in the server's order, oldest first, paged with `/messages` as Alice.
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

    /// The event IDs of `room`'s main sequence and islands, in stored order, with gaps and boundaries.
    func storedOrder(of room: RoomId) async throws -> StoredOrder {
        StoredOrder(rows: try await read { snapshot throws(StoreFailure) in try snapshot.query(StoredItemsQuery.ofRoom, room.rawValue) })
    }

    /// Runs `body` in one fenced write, stamped with the coordinator's test clock, which only the test moves.
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        let now = net.clocks.timeSource.continuousNow
        return try await writer.write(.commandImport(.random()), context: CommitContext(attention: .none, now: now, receivedAt: now), body).value
    }

    /// Runs `body` on a reader snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }

    /// Logs Alice in on a second device with her password.
    private static func secondDevice(of net: NetFixture) async throws -> TestAccount {
        let body: JSONValue = [
            "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(net.alice.userID.rawValue)],
            "password": .string(net.alice.password), "initial_device_display_name": "nio",
        ]
        let root = try await net.server.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/login", body: body), as: nil)
            .requiring(status: 200..<300, path: "login").document().root
        return TestAccount(
            userID: net.alice.userID, deviceID: try DeviceId(try root.decode(String.self, at: "device_id")),
            accessToken: try root.decode(String.self, at: "access_token"), password: net.alice.password)
    }
}

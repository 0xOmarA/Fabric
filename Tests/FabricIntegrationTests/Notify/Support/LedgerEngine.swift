import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricProtocol
import FabricPush
import FabricRichText
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestTime
import FabricVoIP
import FabricWork
import Foundation

/// The sync engine's fixture with PN's ledger on top: the engine tests' store (DC's modules, `account`, `e2ee`) plus
/// the call state and `notify` modules, and an owner whose projections end with `CallStateProjection` and
/// `NotificationLedger` reading EI's decrypted payloads, so the ledger decides on the clear events the engine
/// decrypts (PN 1.6, C4).
enum LedgerEngine {
    /// Runs `body` against a fresh server and a store with the ledger's modules.
    static func with(body: @Sendable (EngineFixture) async throws -> Void) async throws {
        try await NetFixture.with(proxyClock: .real, spill: try SpillHandling.memoryOnly.location()) { net in
            let store = StoreLocation(root: FabricPaths(root: try SpillHandling.memoryOnly.root()), account: net.account)
            let modules = try SchemaModuleSet.accountStore(
                AccountSchema.dataCoreModules + [AccountModule.self, E2EEModule.self, VoIPModule.self, NotifyModule.self])
            _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
            try await body(EngineFixture(net: net, store: store, modules: modules, keys: TestSealingKey()))
        }
    }

    /// Acquires `fixture`'s store as the app with the ledger registered after DC's projections, and writes Alice's
    /// identity binding and Olm account.
    static func acquire(_ fixture: EngineFixture) async throws -> EngineOwner {
        let lease = try await FileLeaseAcquirer(modules: fixture.modules).acquire(fixture.store, as: .app, wait: .immediate)
        let owner = try make(fixture: fixture, lease: lease)
        try await owner.prepareIdentity()
        return owner
    }

    /// The owner's parts, as `EngineOwner.make` builds them, with the ledger's projections.
    private static func make(fixture: EngineFixture, lease: consuming OwnershipLease) throws -> EngineOwner {
        let net = fixture.net
        let me = net.alice.userID
        let own = OwnDevice(user: me, device: net.alice.deviceID, account: net.account)
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "spoiler, hidden", quote: "quote", codeBlock: "code block", listItem: "list item")
        let ledger = NotificationLedger(
            configuration: LedgerConfiguration(
                account: me, accountKey: net.account, plaintext: DecryptedRelationPlaintext(), authenticity: StoredMessageAuthenticity(device: own),
                homeserverClock: UnknownHomeserverClock(), vocabulary: words))
        let projections: [any Projection] = [
            RelationsIndex(ownUser: me, plaintext: DecryptedRelationPlaintext()),
            RoomSummary(ownUser: me, plaintext: DecryptedRelationPlaintext(), previewWords: words),
            UnreadCounts(account: me, plaintext: DecryptedRelationPlaintext()), RoomListOrder(), SpaceGraph(),
            CallStateProjection(ownUser: me, plaintext: NoDecryptedCallPayloads()), ledger,
        ]
        let feed = ChangeFeed()
        ScenarioAudit.register(store: fixture.store, sealing: fixture.keys, projections: projections)
        let writer = try FencedWriter(store: fixture.store, lease: lease, registry: try ProjectionRegistry(projections), sealing: fixture.keys, feed: feed)
        let readers = try ReaderPool(store: fixture.store, connections: ReaderCount(2), profile: .host, sealing: fixture.keys)
        let custody = ImmediateCustody()
        let sender = net.coordinator
        var kinds = IntentKindRegistry()
        let steps = StateSnapshotSteps(sender: sender, account: net.account, readers: readers, paths: fixture.store.paths, ingest: RoomStateIngest(account: me))
        try kinds.register(RepairRoomKind(steps: steps, account: me, projections: projections))
        try kinds.register(RefreshRoomStateKind(steps: steps))
        try kinds.register(ResolveSendersKind(sender: sender, account: net.account))
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        try kinds.register(ClaimKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(SendToDeviceKind(device: own, sender: sender, custody: custody, readers: readers))
        try kinds.register(RequestKeyKind(device: own, sender: sender, custody: custody))
        try kinds.register(RepairChannelKind(device: own, sender: sender, custody: custody, tracker: DeviceTracker(creator: IntentCreator(kinds: kinds))))
        let sources = DecryptionSources(
            events: StoredEncryptedEvents(), membership: VisibleMembershipAtEvent(), relevance: NotifyingRelevance(), backup: NoKeyBackup())
        return EngineOwner(
            fixture: fixture, writer: writer, readers: readers, feed: feed, kinds: kinds,
            crypto: CryptoIngest(device: own, creator: IntentCreator(kinds: kinds), sources: sources), own: own, projections: projections,
            homeserverClock: ObservedHomeserverClock(continuous: net.clocks.continuous))
    }

    /// Alice's push rules as tuwunel holds them (`GET /pushrules/`).
    static func rules(_ fixture: EngineFixture) async throws -> PushRuleset {
        PushRuleset(try await ruleset(fixture), ownUserId: fixture.alice)
    }

    /// Alice's `global` ruleset as tuwunel serves it (`GET /pushrules/`), each rule as decoded from the wire.
    static func ruleset(_ fixture: EngineFixture) async throws -> PushRulesetDefinition {
        try await fixture.net.server.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/pushrules/"), as: fixture.net.alice)
            .requiring(status: 200..<300, path: "pushrules").document().root.decode(PushRulesetDefinition.self, at: "global")
    }

    /// Submits the push-rule edits of a setting as Alice, one per-rule request each, as DC's shared-document edit
    /// does after its merge.
    static func apply(_ edits: [SharedDocumentEdit], _ fixture: EngineFixture) async throws {
        for edit in edits {
            guard case .pushRule(let target, let patch) = edit else {
                throw HarnessFailure.malformed(what: "setting edit", reason: "not a push rule")
            }
            let path = "/_matrix/client/v3/pushrules/global/\(target.kind.rawValue)/\(PushTwinScenario.segment(target.rule.rawValue))"
            let request: RawAdminRequest
            switch patch {
            case .setEnabled(let state):
                request = RawAdminRequest(method: .put, path: path + "/enabled", body: ["enabled": .bool(state == .enabled)])
            case .setActions(let actions):
                request = RawAdminRequest(method: .put, path: path + "/actions", body: ["actions": .array(actions)])
            case .add(let body, _):
                request = RawAdminRequest(method: .put, path: path, body: body.jsonValue())
            case .delete:
                request = RawAdminRequest(method: .delete, path: path)
            }
            _ = try await fixture.net.server.request(request, as: fixture.net.alice).requiring(status: 200..<300, path: path)
        }
    }

    /// The event IDs tuwunel notified Alice of (`GET /notifications`, every page).
    static func notified(_ fixture: EngineFixture) async throws -> Set<String> {
        var found: Set<String> = []
        var from: String?
        repeat {
            var query = ["limit": "100"]
            if let from {
                query["from"] = from
            }
            let page = try await fixture.net.server.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/notifications", query: query), as: fixture.net.alice
            ).requiring(status: 200..<300, path: "notifications").document().root
            for notification in try page.member("notifications").elements() {
                found.insert(try notification.member("event").decode(String.self, at: "event_id"))
            }
            from = try page.decodeIfPresent(String.self, at: "next_token")
        } while from != nil
        return found
    }

    /// The ledger's candidate state of `event` in `room`, absent when it has none.
    static func candidate(_ event: EventId, in room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> CandidateState? {
        guard let nid = try snapshot.query(EventNidQuery.byId, event.rawValue).first else {
            return nil
        }
        return try LedgerInspection.candidates(of: room, in: snapshot).first { $0.event?.value == nid }?.state
    }
}

/// Reads an event's numeric ID.
enum EventNidQuery: StoreQuery {
    /// By event ID.
    case byId

    /// The event ID.
    typealias Bindings = String
    /// The numeric ID.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT event_nid FROM event_ref WHERE event_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

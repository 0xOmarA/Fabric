import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricProtocol
import FabricRichText
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestTime
import FabricWork

/// One account store whose writer runs every projection a running account registers (`AccountComposition`, so the
/// notification ledger reads EI's stored decryptions through `StoredMessageAuthenticity` and `DecryptedRelationPlaintext`),
/// with an Olm account and EI's decryption over the production sources (`StoredEncryptedEvents`,
/// `HistoryVisibilityMembership`, `LedgerRelevance`). Rooms are joined through `RoomStateIngest`, and encrypted events
/// are placed by `TimelineMerge` and decrypted in the same live sync commit, as the batch's step 5 does, so the ledger's
/// pass sees each event decrypted (DC 6.4; EI 1.20).
struct ComposedAccountUnit {
    /// The account's user.
    static let me = try! UserId("@me:fabric.test")
    /// This device.
    static let own = OwnDevice(user: me, device: try! DeviceId("MEDEVICE"), account: try! AccountKey("fedcba9876543210fedcba9876543210"))

    /// The store.
    let store: StoreLocation
    /// The owner's writer, registered with the composition's projections.
    let writer: FencedWriter
    /// Reader connections.
    let readers: ReaderPool
    /// The writer's change feed.
    let feed: ChangeFeed
    /// The composition's notification ledger, whose owner memory `LedgerDeadlines` reads.
    let ledger: NotificationLedger
    /// EI's ingest over the production sources.
    let ingest: CryptoIngest
    /// The intent creator of EI's kinds.
    let creator: IntentCreator

    /// A fresh store, bound and with an Olm account.
    static func make() async throws -> ComposedAccountUnit {
        let store = StoreLocation(root: FabricPaths(root: try TestScratch.newFolder(named: "composed")), account: own.account)
        _ = try AccountStoreFile.create(store, modules: try composition().modules, creator: .app)
        let unit = try await open(store)
        let creator = unit.creator
        try await unit.write(.commandImport(TraceID.random())) { txn throws(StoreFailure) in
            try RawBinding.insert(in: &txn)
            try txn.execute(UnitDeviceSince.set, Int64(1_000), effect: .bookkeeping)
            _ = try KeyMaintenance(creator: creator).createAccount(for: own, in: &txn)
        }
        return unit
    }

    /// The same store under a new owner: this owner's lease is released, and the next one's composition starts with an
    /// empty ledger memory, as a new process's does.
    func reopened() async throws -> ComposedAccountUnit {
        await writer.release()
        return try await Self.open(store)
    }

    /// Releases the owner's lease.
    func release() async {
        await writer.release()
    }

    /// The projections a running account registers.
    private static func composition() throws -> AccountComposition {
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "hidden", quote: "quote", codeBlock: "code", listItem: "item")
        return try AccountComposition(device: own, homeserverClock: ObservedHomeserverClock(continuous: ManualClock()), vocabulary: words, access: .member)
    }

    /// Acquires `store` and builds its writer, readers and ingest over a fresh composition.
    private static func open(_ store: StoreLocation) async throws -> ComposedAccountUnit {
        let composition = try composition()
        let keys = FixtureSealingKey()
        let lease = try await FileLeaseAcquirer(modules: composition.modules).acquire(store, as: .app, wait: .immediate)
        let feed = ChangeFeed()
        let writer = try FencedWriter(store: store, lease: lease, registry: composition.registry, sealing: keys, feed: feed)
        let readers = try ReaderPool(store: store, connections: ReaderCount(1), profile: .host, sealing: keys)
        var kinds = IntentKindRegistry()
        let sender = UnreachableServer()
        let custody = OpenCustody()
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        try kinds.register(ClaimKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(SendToDeviceKind(device: own, sender: sender, custody: custody, readers: readers))
        try kinds.register(RepairChannelKind(device: own, sender: sender, custody: custody, tracker: DeviceTracker(creator: IntentCreator(kinds: kinds))))
        try kinds.register(RequestKeyKind(device: own, sender: sender, custody: custody))
        let creator = IntentCreator(kinds: kinds)
        return ComposedAccountUnit(
            store: store, writer: writer, readers: readers, feed: feed, ledger: composition.ledger,
            ingest: CryptoIngest(
                device: own, creator: creator,
                sources: DecryptionSources(
                    events: StoredEncryptedEvents(), membership: HistoryVisibilityMembership(account: me), relevance: LedgerRelevance(),
                    backup: NoKeyBackup())),
            creator: creator)
    }

    /// Runs `body` in one write of `origin`.
    @discardableResult
    func write<Value: Sendable>(_ origin: CommitOrigin, _ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await writer.write(origin, context: CryptoStore.context, body).value
    }

    /// Runs `body` on a fresh snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }

    /// Joins encrypted `room` (version 11, shared history) with the account and `members` joined, all state known.
    func join(_ room: RoomId, members: [UserId]) async throws {
        let creator = members.first ?? Self.me
        var state = [
            #"{"event_id":"$create","type":"m.room.create","state_key":"","sender":"\#(creator.rawValue)","origin_server_ts":1700000000000,"content":{"room_version":"11"}}"#,
            #"{"event_id":"$encryption","type":"m.room.encryption","state_key":"","sender":"\#(creator.rawValue)","origin_server_ts":1700000000000,"content":{"algorithm":"m.megolm.v1.aes-sha2"}}"#,
            #"{"event_id":"$visibility","type":"m.room.history_visibility","state_key":"","sender":"\#(creator.rawValue)","origin_server_ts":1700000000000,"content":{"history_visibility":"shared"}}"#,
        ]
        for (index, user) in ([Self.me] + members).enumerated() {
            state.append(
                #"{"event_id":"$member\#(index)","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000000000,"content":{"membership":"join"}}"#
            )
        }
        let events = try state.map { json in TimelineEvent.decode(try JSONDocument.parse(Array(json.utf8)).root, room: .container(room)) }
        let delta = RoomDelta(
            room: room, section: .join,
            state: .after(StateBlock(events: events), scope: .complete(types: StateTypeSelection(types: .all, members: .complete))),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: Self.me)
        try await write(.commandImport(TraceID.random())) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                _ = try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// Stores the inbound copy of `session` created by `creator`'s device with `evidence`, as a room key from that
    /// device delivers it (a direct session).
    func deliver(_ session: MegolmOutboundState, in room: RoomId, creator: UserId, curve: Curve25519PublicKey, ed25519: Ed25519PublicKey, evidence: SenderEvidence)
        async throws
    {
        let state = try Megolm.inbound(importing: try Megolm.export(Megolm.inbound(fromOutbound: session), at: MessageIndex(0)))
        let decryption = ingest.decryption
        try await write(.commandImport(TraceID.random())) { txn throws(StoreFailure) in
            let sender = InboundSender(curve: curve, user: try txn.intern(creator), claimedEd25519: ed25519)
            _ = try decryption.deliver(
                [InboundCopy(state: state, room: try txn.intern(room), sender: sender, provenance: .direct(evidence), sharedHistory: .notShared)], in: &txn)
        }
    }

    /// Places a text message `body` from `sender`, encrypted with `session`, at the live end of `room` in one sync
    /// commit of an unobserved window that also decrypts it; `age` (its `unsigned.age` in milliseconds) above two
    /// minutes makes it a catch-up candidate (PN 1.3.4).
    func placeEncrypted(
        _ id: String, body: String, from sender: UserId, in room: RoomId, session: inout MegolmOutboundState, age: Int = 1_000
    ) async throws {
        let payload: JSONValue = ["type": "m.room.message", "content": ["msgtype": "m.text", "body": .string(body)], "room_id": room.jsonValue()]
        let encryption = try Megolm.encrypt(session, payload.encoded())
        session = encryption.successor
        let sessionId = try FabricCore.MegolmSessionId(session.sessionId.value)
        let json =
            #"{"event_id":"\#(id)","type":"m.room.encrypted","sender":"\#(sender.rawValue)","origin_server_ts":1700000100000,"unsigned":{"age":\#(age)},"content":{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":"\#(encryption.message.base64)","session_id":"\#(sessionId.rawValue)"}}"#
        guard case .valid(let event, let raw) = TimelineEvent.decode(try JSONDocument.parse(Array(json.utf8)).root, room: .container(room)) else {
            throw ComposedUnitError.undecodable(id)
        }
        let batch = try ServerOrderedBatch(room: room, events: [BatchEvent(event, raw: raw.bytes)], arrival: .liveSync, edges: .sync(Self.edges))
        let ingest = self.ingest
        let origin = CommitOrigin.syncBatch(
            TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: 7, count: 32)))
        try await write(origin) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                let evidence = ContinuityEvidence.ofSync(Self.edges, eventCount: 1, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
                guard case .applied = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn),
                    case .interned(let reference) = try txn.lookup(event.eventId)
                else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the event was not placed"))
                }
                let refs = try StoredEncryptedEvents().encryptedEvents([reference.nid], in: txn).map(\.event)
                _ = try ingest.decryptRoomEvents(refs, room: room, prepared: .none, in: &txn)
            }
        }
    }

    /// Starts following `user`'s device list, as a join of an encrypted room does (EI 1.14): `neverQueried`, with a query
    /// asked for that nothing here answers.
    func track(_ user: UserId) async throws {
        try await write(.commandImport(TraceID.random())) { txn throws(StoreFailure) in
            _ = try TrackedUserStore.track(user, nid: try txn.intern(user), in: &txn)
        }
    }

    /// Marks `user`'s list `dirty`, as `device_lists.changed` does (EI 1.14).
    func markListChanged(of user: UserId) async throws {
        try await write(.commandImport(TraceID.random())) { txn throws(StoreFailure) in
            _ = try TrackedUserStore.markDirty(user, nid: try txn.intern(user), in: &txn)
        }
    }

    /// Applies a `/keys/query` answer listing `devices` of `user` with the keys of their secrets and no cross-signing
    /// keys, as the device query's recording transaction does (EI 1.14): pending sender evidence of `user`'s sessions is
    /// upgraded to the device that now matches.
    func applyDeviceList(of user: UserId, devices: [DeviceId: OlmAccountSecrets]) async throws {
        var listed: [JSONObject.Member] = []
        for (device, secrets) in devices.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            let keys = try KeySigning.deviceKeys(of: secrets, for: OwnDevice(user: user, device: device, account: Self.own.account))
            listed.append(JSONObject.Member(key: JSONKey(device.rawValue), value: keys))
        }
        let body: JSONValue = ["device_keys": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(user.rawValue), value: .object(JSONObject(members: listed)))]))]
        try await applyQueryAnswer(body)
    }

    /// Applies a `/keys/query` answer whose `failures` name `server`: every pending list there becomes `failing`.
    func failDeviceQuery(server: String) async throws {
        let body: JSONValue = ["device_keys": .object(JSONObject(members: [])), "failures": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(server), value: .object(JSONObject(members: [])))]))]
        try await applyQueryAnswer(body)
    }

    /// Applies `body` as the answer to every pending query.
    private func applyQueryAnswer(_ body: JSONValue) async throws {
        let result = try DeviceKeysQueryResult(json: try JSONDocument.parse(body.encoded()).root)
        try await write(.commandImport(TraceID.random())) { txn throws(StoreFailure) in
            _ = try DeviceQueryApplication.apply(result, to: try TrackedUserStore.pendingQueries(limit: 10, in: txn), validation: .never, in: &txn)
        }
    }

    /// The texts of the live message notifications.
    func messageTexts() async throws -> [NotificationText] {
        try await read { snapshot throws(StoreFailure) in
            var texts: [NotificationText] = []
            for row in try LedgerInspection.presented(in: snapshot) where row.lane == .messages {
                if let text = try LedgerInspection.request(of: row, in: snapshot)?.text {
                    texts.append(text)
                }
            }
            return texts
        }
    }

    /// The edges of a sync timeline that continues the room.
    static let edges = SyncTimelineEdges(
        limited: .notLimited, prevBatch: nil, requestedLimit: try! TimelineLimit(20), since: try! SyncToken("s1"), epoch: 1)
}

/// Why a fixture step failed.
enum ComposedUnitError: Error {
    /// A test event did not decode.
    case undecodable(String)
}

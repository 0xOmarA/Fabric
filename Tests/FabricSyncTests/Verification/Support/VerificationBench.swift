import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestTime
import FabricWork
import Synchronization

/// EI's verification service as an account runs it, over the send harness's store (DC's modules and EI's `e2ee`): an
/// Olm account, DC's in-room transport (`VerificationRoomSends`, so this device's queued requests and in-room cancels
/// are real send rows), the to-device outbox, `e2ee.queryKeys` telling the service of every answer it records (as the
/// account's composition registers it), and a homeserver clock the test sets. Nothing runs the intents the service
/// creates; the tests read them back, and record a query's answer through the bench's kind. The account is
/// `@me:example.org` on `SENDDEVICE`, and the harness's room is the user's direct chat with Alice.
struct VerificationBench {
    /// Bob, a user who asks this device to verify.
    static let bob = try! UserId("@bob:example.org")
    /// Bob's laptop.
    static let bobDevice = try! DeviceId("BOBDEV")
    /// Bob's phone.
    static let bobPhone = try! DeviceId("BOBPHONE")
    /// Alice, the other member of the harness's room.
    static let alice = UnreadFixture.alice
    /// The direct chat with Alice.
    static let room = SendHarness.room
    /// The homeserver's time when every scenario starts.
    static let start = ServerInstant(milliseconds: 1_700_000_000_000)

    /// The store and its send pipeline.
    let harness: SendHarness
    /// This device.
    let own: OwnDevice
    /// The homeserver clock.
    let clock: SettableHomeserverClock
    /// The local clocks the encryption context bounds its share waits on; nothing advances them, so no bound elapses.
    let time: ManualTimeSource
    /// DC's in-room transport.
    let transport: VerificationRoomSends
    /// The service under test.
    let service: VerificationService
    /// The device-list query kind, telling `service` which users each answer it records covered.
    let queryKeys: QueryKeysKind

    /// A fresh account with its Olm account, the room as its direct chat with Alice, and the clock at `start`.
    static func make() async throws -> VerificationBench {
        let harness = try await SendHarness.make(projections: .relationsAndSummaries)
        try await harness.createOlmAccount()
        try await harness.setDirect(room, user: alice)
        return try compose(harness, time: ManualTimeSource())
    }

    /// A new service and clock at `start` over `bench`'s store, as the next owner of the account starts them.
    static func reopen(_ bench: VerificationBench) async throws -> VerificationBench {
        try compose(bench.harness, time: bench.time)
    }

    /// The service of the account over `harness`'s store, its local clocks `time`'s. As in the account's composition, the
    /// creators' registry is a first pass holding a query kind that tells nobody, and the query kind the bench records
    /// answers through is built over the service (nothing runs the registry's kinds here).
    private static func compose(_ harness: SendHarness, time: ManualTimeSource) throws -> VerificationBench {
        let own = OwnDevice(user: SendHarness.me, device: try DeviceId("SENDDEVICE"), account: harness.schema.store.account)
        var kinds = harness.kinds
        try kinds.register(QueryKeysKind(device: own, sender: harness.server))
        try kinds.register(SendToDeviceKind(device: own, sender: harness.server, custody: UnusedCustody(), readers: harness.readers))
        let creator = IntentCreator(kinds: kinds)
        let clock = SettableHomeserverClock(start)
        let transport = VerificationRoomSends(account: SendHarness.me, creator: creator)
        let release = BlockedSendRelease(
            context: EncryptionContext(device: own, facts: DataCoreRoomFacts(account: SendHarness.me), policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: clock, time: time.timeSource),
            kinds: kinds)
        let service = VerificationService(device: own, creator: creator, clock: clock, room: transport, release: release)
        let queryKeys = QueryKeysKind(device: own, sender: harness.server, changes: .serverChanges, answers: service)
        return VerificationBench(harness: harness, own: own, clock: clock, time: time, transport: transport, service: service, queryKeys: queryKeys)
    }

    /// Runs `body` with the service in one write.
    @discardableResult
    func write<Value: Sendable>(_ body: @escaping @Sendable (VerificationService, inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        let service = self.service
        return try await harness.write { txn throws(StoreFailure) in try body(service, &txn) }
    }

    /// Records the `/keys/query` response `body` through `e2ee.queryKeys`'s recording step, the bench's `queryKeys`, which
    /// tells the service the users it covered, for `batch` (the users whose lists are due now unless given).
    func recordQueryAnswer(_ body: JSONValue, to batch: [PendingQuery]? = nil) async throws {
        let result = try DeviceKeysQueryResult(json: try JSONDocument.parse(body.encoded()).root)
        let kind = queryKeys
        try await write { _, txn throws(StoreFailure) in
            let covered: [PendingQuery]
            if let batch {
                covered = batch
            } else {
                covered = try TrackedUserStore.pendingQueries(limit: QueryKeysKind.batchLimit, in: txn)
            }
            _ = try kind.record(.query, .devices(result, .never), QueryKeysPayload(phase: .querying(covered)), in: &txn)
        }
    }

    /// Follows `users`' device lists, as a shared room does; a user not followed yet is due for its first query.
    func track(_ users: [UserId]) async throws {
        try await write { _, txn throws(StoreFailure) in
            for user in users {
                _ = try TrackedUserStore.track(user, nid: try txn.intern(user), in: &txn)
            }
        }
    }

    /// The state of `user`'s device list, when it is followed.
    func listState(of user: UserId) async throws -> DeviceListState? {
        try await write { _, txn throws(StoreFailure) in
            guard case .found(let record) = try TrackedUserStore.user(try txn.intern(user), in: txn) else {
                return nil
            }
            return record.listState
        }
    }

    /// Takes in Bob's to-device event of `type` with `content`.
    func receive(_ type: VerificationEventType, _ content: JSONValue, from sender: UserId = bob) async throws {
        try await write { service, txn throws(StoreFailure) in try service.receive(toDevice: type, sender: sender, content: content, in: &txn) }
    }

    /// Takes in an in-room event of the room.
    func receive(inRoom event: RoomVerificationEvent) async throws {
        try await write { service, txn throws(StoreFailure) in try service.receiveInRoom(event, in: &txn) }
    }

    /// The flows EI's reader shows.
    func flows() async throws -> [FlowSummary] {
        let reader = VerificationFlowReader(device: own)
        return try await harness.read { snapshot throws(StoreFailure) in try reader.flows(in: snapshot) }
    }

    /// The open requests EI's reader shows.
    func requestedFlows() async throws -> [RequestedFlow] {
        let reader = VerificationFlowReader(device: own)
        return try await harness.read { snapshot throws(StoreFailure) in try reader.requestedFlows(in: snapshot) }
    }

    /// The phase of flow `id` as the reader shows it.
    func phase(_ id: String) async throws -> VerificationPhase? {
        let reader = VerificationFlowReader(device: own)
        let flow = try FlowID(id)
        return try await harness.read { snapshot throws(StoreFailure) in try reader.flow(flow, in: snapshot) }?.phase
    }

    /// Every flow row the store holds, placeholders included.
    func storedFlowCount() async throws -> Int {
        let own = self.own
        return try await harness.read { snapshot throws(StoreFailure) in try VerificationFlowStore.all(own: own, in: snapshot).count }
    }

    /// The verification messages queued as to-device sends, in order: event type, recipient device and content.
    func toDeviceSends() async throws -> [ToDeviceSend] {
        try await harness.read { snapshot throws(StoreFailure) in
            var sends: [ToDeviceSend] = []
            for row in try snapshot.query(BenchIntents.ofKind, SendToDeviceKind.id.rawValue) {
                guard case .found(let payload) = try IntentRecords.payload(of: row.id, as: SendToDeviceKind.self, in: snapshot),
                    case .plaintext(let type, let messages) = payload.message
                else {
                    continue
                }
                for message in messages {
                    guard case .device(let device) = message.target else {
                        continue
                    }
                    sends.append(ToDeviceSend(type: type.rawValue, device: device, content: message.content))
                }
            }
            return sends
        }
    }

    /// The in-room verification events queued on the room's verification lane, in order: event type and content.
    func roomSends() async throws -> [RoomSend] {
        try await harness.read { snapshot throws(StoreFailure) in
            var sends: [RoomSend] = []
            for row in try snapshot.query(BenchIntents.ofKind, SendRoomEventKind.id.rawValue) {
                guard case .found(let payload) = try IntentRecords.payload(of: row.id, as: SendRoomEventKind.self, in: snapshot),
                    case .verification = payload.lane, case .found(let record) = try OutgoingRows.record(of: payload.transaction, in: snapshot)
                else {
                    continue
                }
                sends.append(RoomSend(type: payload.eventType.rawValue, content: .object(try OutgoingRows.content(of: record, in: snapshot))))
            }
            return sends
        }
    }

    /// The intents of `kind` the store holds, oldest first.
    func intents(ofKind kind: IntentKindID) async throws -> [IntentID] {
        try await harness.read { snapshot throws(StoreFailure) in try snapshot.query(BenchIntents.ofKind, kind.rawValue).map(\.id) }
    }

    /// The room-event send intents queued so far, oldest first.
    func roomSendIntents() async throws -> [IntentID] {
        try await harness.read { snapshot throws(StoreFailure) in try snapshot.query(BenchIntents.ofKind, SendRoomEventKind.id.rawValue).map(\.id) }
    }

    /// Runs the harness's intent engine until intent `id` ends and returns its outcome. The engine runs on a manual
    /// time source whose sleepers a `SleeperWaker` wakes as soon as they park, so a retry's backoff ends at once in
    /// clock time and nothing waits on real time; the waker stops after the engine task ends.
    func runUntilDone(_ id: IntentID) async -> IntentOutcome {
        let time = ManualTimeSource()
        let waker = SleeperWaker.start(time)
        let engine = IntentEngine(
            writer: harness.writer, readers: harness.readers, feed: harness.feed, kinds: harness.kinds, conditions: AlwaysOnline(),
            time: time.timeSource, jitter: .none)
        let handle = engine.handle(for: id)
        let task = Task { try await engine.run() }
        let outcome = await handle.outcome()
        task.cancel()
        _ = await task.result
        waker.cancel()
        _ = await waker.value
        return outcome
    }

    /// Bob's to-device request `id` from `device` offering `methods`, stamped `timestamp`.
    static func request(_ id: String, device: DeviceId = bobDevice, methods: [String] = ["m.sas.v1"], timestamp: ServerInstant = start) -> JSONValue {
        [
            "from_device": .string(device.rawValue), "methods": .array(methods.map { .string($0) }), "timestamp": .number(JSONNumber(timestamp.milliseconds)),
            "transaction_id": .string(id),
        ]
    }

    /// Bob's to-device cancel of `id` with `code`.
    static func cancel(_ id: String, code: String) -> JSONValue {
        ["code": .string(code), "reason": "cancelled", "transaction_id": .string(id)]
    }

    /// Bob's request-less SAS start `id` from `device` (nio).
    static func legacyStart(_ id: String, device: DeviceId = bobDevice) -> JSONValue {
        [
            "from_device": .string(device.rawValue), "method": "m.sas.v1", "key_agreement_protocols": ["curve25519-hkdf-sha256"], "hashes": ["sha256"],
            "message_authentication_codes": ["hkdf-hmac-sha256.v2"], "short_authentication_string": ["decimal", "emoji"],
            "transaction_id": .string(id),
        ]
    }

    /// An in-room request event `id` from `sender`'s `device` to `to`, at `timestamp`.
    static func roomRequest(_ id: String, from sender: UserId, device: String, to: UserId, timestamp: ServerInstant = start) throws -> RoomVerificationEvent {
        RoomVerificationEvent(
            room: room, eventId: try EventId(id), sender: sender, type: "m.room.message",
            content: [
                "msgtype": "m.key.verification.request", "body": "verify", "from_device": .string(device), "methods": ["m.sas.v1"],
                "to": .string(to.rawValue),
            ],
            originServerTimestamp: timestamp.milliseconds)
    }

    /// An in-room flow event `id` of `type` from `sender`'s `device`, relating to the request `request`.
    static func roomEvent(_ id: String, type: String, from sender: UserId, device: String, relatingTo request: String, content extra: [String: JSONValue] = [:])
        throws -> RoomVerificationEvent
    {
        var members = JSONObject()
        members["from_device"] = .string(device)
        members["m.relates_to"] = ["rel_type": "m.reference", "event_id": .string(request)]
        for (key, value) in extra.sorted(by: { $0.key < $1.key }) {
            members[JSONKey(key)] = value
        }
        return RoomVerificationEvent(
            room: room, eventId: try EventId(id), sender: sender, type: type, content: .object(members), originServerTimestamp: start.milliseconds)
    }
}

/// A homeserver clock the test sets.
final class SettableHomeserverClock: HomeserverClock {
    /// The time now.
    private let current: Mutex<ServerInstant>

    /// A clock at `instant`.
    init(_ instant: ServerInstant) {
        current = Mutex(instant)
    }

    /// The time the test set.
    func now() -> Knowledge<ServerInstant> {
        .known(current.withLock { $0 })
    }

    /// Moves the clock to `instant`.
    func set(_ instant: ServerInstant) {
        current.withLock { $0 = instant }
    }
}

/// One queued to-device verification message.
struct ToDeviceSend: Sendable, Equatable {
    /// The event type.
    let type: String
    /// The recipient device.
    let device: DeviceId
    /// The content.
    let content: JSONValue

    /// The content's `code`, for a cancel.
    var code: String? {
        guard case .object(let object) = content, case .string(let code)? = object["code"] else {
            return nil
        }
        return code
    }

    /// The content's `transaction_id`.
    var transaction: String? {
        guard case .object(let object) = content, case .string(let id)? = object["transaction_id"] else {
            return nil
        }
        return id
    }
}

/// One queued in-room verification event.
struct RoomSend: Sendable, Equatable {
    /// The event type.
    let type: String
    /// The content.
    let content: JSONValue

    /// The content's `code`, for a cancel.
    var code: String? {
        guard case .object(let object) = content, case .string(let code)? = object["code"] else {
            return nil
        }
        return code
    }

    /// The event the content relates to.
    var relatesTo: String? {
        guard case .object(let object) = content, case .object(let relation)? = object["m.relates_to"], case .string(let id)? = relation["event_id"] else {
            return nil
        }
        return id
    }
}

/// The custody of a store whose to-device intents never run.
struct UnusedCustody: OutboundCustody {
    /// Outbound crypto may run.
    func awaitOutboundAllowed() async {}

    /// Every watermark counts as mirrored.
    func awaitMirrored(_ watermark: CustodyWatermark) async -> MirrorReadiness {
        .mirrored
    }
}

/// The intents of one kind, oldest first.
private enum BenchIntents: StoreQuery {
    /// By kind.
    case ofKind

    /// The kind's ID.
    typealias Bindings = String
    /// One ID.
    typealias Row = BenchIntentID

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE kind = ? ORDER BY created_commit, rowid" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// One intent ID row.
private struct BenchIntentID: Sendable, SQLRowDecodable {
    /// The ID.
    let id: IntentID

    /// Decodes `intent_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            id = try IntentID(bytes: try row.blob(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
    }
}

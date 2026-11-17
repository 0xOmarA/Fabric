import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestTime
import FabricWork
import Foundation
import Synchronization

/// One Fabric device with the encryption service of W6.2 against a real homeserver: its store (DC's modules,
/// `account`, `e2ee`), the E2EE core kinds plus `CompleteSharesKind`, `CryptoIngest`, DC's room facts, and a
/// test-side `/sync` that applies each response's head sections to the ingest and its joined rooms' state to
/// DC's room state with the batch's membership step, in one transaction, as DC's batch applier will (backbone
/// 2.2 steps 2, 3 and 5). The homeserver clock follows the responses' `Date` and measures the time since on the
/// device's manual clock, as the share waits, the intent engine's backoffs and the coordinator's deadlines do: a bound
/// or a retry comes only when the test advances `time`.
final class EncryptionDevice: Sendable {
    /// The device.
    let own: OwnDevice
    /// Its store.
    let store: E2EEStore
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// The ingest.
    let ingest: CryptoIngest
    /// The service under test.
    let service: EncryptionService
    /// The homeserver clock fed by every response.
    let clock: ObservedHomeserverClock
    /// The request sender every kind and the test sync use.
    let sender: any RequestSender
    /// The clocks every component of the device runs on, which the test moves.
    let time: ManualTimeSource
    /// The last applied `next_batch`.
    private let position = Mutex<SyncToken?>(nil)

    /// A device from its parts.
    private init(
        own: OwnDevice, store: E2EEStore, kinds: IntentKindRegistry, ingest: CryptoIngest, service: EncryptionService,
        clock: ObservedHomeserverClock, sender: any RequestSender, time: ManualTimeSource
    ) {
        self.own = own
        self.store = store
        self.kinds = kinds
        self.ingest = ingest
        self.service = service
        self.clock = clock
        self.sender = sender
        self.time = time
    }

    /// A device of `account` sending through `sender` under `policy` on `time`, with its Olm account created and its
    /// first upload queued.
    static func create(
        user: UserId, device: DeviceId, account: AccountKey, sender: any RequestSender, policy: any SharingPolicySource,
        time: ManualTimeSource
    ) async throws -> EncryptionDevice {
        let own = OwnDevice(user: user, device: device, account: account)
        let store = try await E2EEStore.create(account: account)
        let custody = ImmediateCustody()
        let clock = ObservedHomeserverClock(continuous: time.continuous)
        let context = EncryptionContext(device: own, facts: DataCoreRoomFacts(account: user), policy: policy, homeserverClock: clock, time: time.timeSource)
        // Built twice, as the owner builds its kinds: every kind's creator, the device-list answers' late-share wake
        // (`DeferredShareWake`, which the owner registers) included, sees the whole registry of the first pass.
        let register = { (creators: IntentKindRegistry) throws -> IntentKindRegistry in
            var kinds = IntentKindRegistry()
            let creator = IntentCreator(kinds: creators)
            try kinds.register(UploadKeysKind(device: own, sender: sender, custody: custody))
            try kinds.register(QueryKeysKind(device: own, sender: sender, changes: .serverChanges, answers: DeferredShareWake(creator: creator), clock: clock))
            try kinds.register(ClaimKeysKind(device: own, sender: sender, custody: custody, opened: OwedShareWake(creator: creator)))
            try kinds.register(SendToDeviceKind(device: own, sender: sender, custody: custody, readers: store.readers))
            try kinds.register(CompleteSharesKind(context: context, creator: creator))
            // A repaired channel queues the late-key completion of the keys it owes, through this creator.
            try kinds.register(RepairChannelKind(device: own, sender: sender, custody: custody, creator: creator))
            return kinds
        }
        let kinds = try register(try register(IntentKindRegistry()))
        let creator = IntentCreator(kinds: kinds)
        let created = EncryptionDevice(
            own: own, store: store, kinds: kinds, ingest: CryptoIngest(device: own, creator: creator, sources: .detached),
            service: EncryptionService(context: context, creator: creator), clock: clock, sender: sender, time: time)
        let keys = KeyMaintenance(creator: creator)
        _ = try await store.write { txn throws(StoreFailure) in try keys.createAccount(for: own, in: &txn) }
        return created
    }

    /// Runs the intent engine until no E2EE intent is pending, then stops it.
    func settle() async throws {
        try await withEngine { engine in
            while let next = try await self.store.read({ txn throws(StoreFailure) in try txn.query(LiveIntentProbe.live, NoBindings()) }).first {
                let outcome = await NamedWait.until("intent \(next.kind) settles") { await engine.handle(for: next.id).outcome() }
                if case .engineStopped = outcome {
                    throw E2EEDeviceError.engineStopped(next.kind)
                }
            }
        }
    }

    /// Runs `body` while an intent engine over this device runs as a tracked task of `time` (so the scenario's
    /// `settle()` waits for it), then stops the engine the way a killed process stops: whatever step was in flight
    /// never records. A failed step retries only when the test advances `time` past its backoff.
    func withEngine<Result: Sendable>(_ body: (IntentEngine) async throws -> Result) async throws -> Result {
        let engine = IntentEngine(
            writer: store.writer, readers: store.readers, feed: store.feed, kinds: kinds, conditions: AlwaysOnline(), time: time.timeSource,
            jitter: .none)
        if case .stopped(let stop) = try await engine.runUntilQuiescent() {
            throw EncryptionDeviceError.engineEnded(stop)
        }
        let result: Swift.Result<Result, any Error>
        do {
            result = .success(try await body(engine))
        } catch {
            result = .failure(error)
        }
        await engine.stop()
        return try result.get()
    }

    /// Syncs once with `timeout=0` and applies the response: to-device events and key metadata, then each
    /// joined room's state with its membership changes, in one transaction.
    @discardableResult
    func sync() async throws -> DeviceSync {
        let since = position.withLock { $0 }
        let issuedAt = try await store.commitSeq()
        let received = try await sender.send(
            Sync(since: since, serverTimeout: .zero, profile: .standard), scope: own.scope,
            options: SendOptions(priority: .userInitiated, trace: TraceID.random()))
        guard case .memory(let bytes) = received.value.body else {
            throw E2EEDeviceError.spilledSync
        }
        if case .known(let date) = received.serverDate {
            clock.observe(date)
        }
        let root = try JSONDocument.parse(bytes).root
        let head = try SyncHead(json: root)
        let rooms = try JoinedRooms.read(root, initial: since == nil)
        let context = IngestContext(
            continuity: since.map { .incremental(since: $0) } ?? .initial(previous: nil), nextBatch: head.nextBatch,
            issuedAtCommit: issuedAt, serverTime: received.serverDate, toDeviceCount: head.toDevice.count)
        let ingest = self.ingest
        let user = own.user
        let kind: SyncBatchKind = since == nil ? .skeleton(.initialLogin) : .incremental(.unobserved)
        let summary = try await store.write { txn throws(StoreFailure) in
            let summary = try ingest.applyToDevice(head.toDevice, context: context, in: &txn)
            try ingest.applyKeyMetadata(head.keyMetadata, context: context, in: &txn)
            for room in rooms {
                let outcome = try RoomStateIngest(account: user).apply(room.delta, from: .stream(kind), in: &txn)
                try ingest.applyMembershipChanges(
                    MembershipChanges(
                        encryption: JoinedRooms.knowledge(outcome.encryption.after),
                        transitions: outcome.memberChanges.map(JoinedRooms.transition), timeline: room.timeline),
                    room: room.delta.room, in: &txn)
            }
            return summary
        }
        position.withLock { $0 = head.nextBatch }
        return DeviceSync(summary: summary, body: bytes)
    }

    /// Forgets the stored sync position, so the next sync starts the stream again without `since`, as a continuity
    /// loss does (DC 6.8): its state blocks are complete snapshots.
    func resetPosition() {
        position.withLock { $0 = nil }
    }

    /// The ID of `room`'s outbound session, if it has one.
    func outboundSession(of room: RoomId) async throws -> OutboundSessionRef? {
        try await store.read { txn throws(StoreFailure) in
            guard case .interned(let nid) = try txn.lookup(room), case .found(let stored) = try OutboundMegolmStore.session(for: nid, in: txn),
                let id = try? MegolmSessionId(stored.sessionId.value)
            else {
                return nil
            }
            return OutboundSessionRef(sessionId: id)
        }
    }

    /// DC's encryption state of `room`, as the room shows it.
    func encryption(of room: RoomId) async throws -> FabricSync.RoomEncryption {
        let user = own.user
        return try await store.read { txn throws(StoreFailure) in try RoomFacts(account: user).encryption(of: room, in: txn) }
    }

    /// The stored device IDs of `user`, listed or deleted, with their conflict marks.
    func devices(of user: UserId) async throws -> [StoredDevice] {
        try await store.read { txn throws(StoreFailure) in
            guard case .interned(let nid) = try txn.lookup(user) else {
                return []
            }
            return try DeviceStore.devices(of: nid, in: txn)
        }
    }
}

/// Why a device's engine could not run.
enum EncryptionDeviceError: Error {
    /// The engine's loop ended before the body ran.
    case engineEnded(EngineStop)
}

/// What one test sync applied.
struct DeviceSync: Sendable {
    /// The to-device step's summary.
    let summary: ToDeviceSummary
    /// The response bytes.
    let body: [UInt8]
}

/// The joined rooms of a `/sync` response as DC's normaliser hands them to the batch: state block, timeline and
/// whether the timeline was limited.
enum JoinedRooms {
    /// The joined rooms of `root`; the first response's state blocks are complete snapshots.
    static func read(_ root: JSONView, initial: Bool) throws -> [JoinedRoom] {
        guard let joined = root[JSONKey("rooms")]?[JSONKey("join")] else {
            return []
        }
        return try joined.members().map { member in
            let room = try RoomId(member.key.rawValue)
            let view = member.value
            let state = try (view[JSONKey("state")]?[JSONKey("events")]?.elements() ?? []).map { TimelineEvent.decode($0, room: .container(room)) }
            let timelineView = view[JSONKey("timeline")]
            let timeline = try (timelineView?[JSONKey("events")]?.elements() ?? []).map { TimelineEvent.decode($0, room: .container(room)) }
            let limited = try timelineView?.decodeIfPresent(Bool.self, at: "limited") ?? false
            let scope: SnapshotScope = initial ? .complete(types: StateTypeSelection(types: .all, members: .complete)) : .delta
            let delta = RoomDelta(
                room: room, section: .join, state: .beforeThenTimeline(StateBlock(events: state), scope: scope),
                timeline: TimelineBatch(events: timeline, limited: limited ? .limited : .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(50)),
                receipts: [], accountData: [], hints: .none)
            return JoinedRoom(delta: delta, timeline: limited ? .limited : .continuous)
        }
    }

    /// DC's encryption state as the membership step's knowledge.
    static func knowledge(_ encryption: FabricSync.RoomEncryption) -> RoomEncryptionKnowledge {
        switch encryption {
        case .unknown: .unknown
        case .unencrypted: .unencrypted
        case .encrypted: .encrypted
        }
    }

    /// One member's index change as the membership step's transition.
    static func transition(_ change: MemberChange) -> MembershipTransition {
        MembershipTransition(user: change.user, before: presence(change.before), after: presence(change.after))
    }

    /// One index row as presence.
    private static func presence(_ state: MemberIndexState) -> MemberPresence {
        switch state {
        case .absent: .absent
        case .present(let membership): .present(membership)
        }
    }
}

/// One joined room of a response.
struct JoinedRoom: Sendable {
    /// The normalised delta.
    let delta: RoomDelta
    /// Whether its timeline was limited.
    let timeline: TimelineContinuity
}

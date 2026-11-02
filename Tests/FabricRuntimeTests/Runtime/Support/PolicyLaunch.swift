import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricWork

/// One launch of the production `ProcessRuntime` over a `RuntimeUnit` that owns one signed-in account, for the
/// capability tests of the key sharing policy (EI 1.18, 1.34; owner decision 15): the policy command goes through the
/// account runtime's own inbox submitter and importer, and a share is planned by the encryption service the runtime's
/// `OwnerAssembly` composed, so a composition that dropped the `e2ee.sharingPolicy` handler or applied any policy but
/// the stored one is seen.
///
/// The unit's homeserver never answers, so nothing else of the runtime moves the facts a share reads: the test writes
/// the room, the peer's device and the Olm session to it through the owner's writer, and tells the account's
/// homeserver clock the time a response would have carried.
struct PolicyLaunch: Sendable {
    /// The server time every launch observes: 2025-10-09, an arbitrary fixed instant.
    static let now = ServerInstant(milliseconds: 1_760_000_000_000)

    /// The process runtime.
    let runtime: ProcessRuntime
    /// Its run.
    let running: Task<Void, Never>
    /// The account's runtime of this lease.
    let owner: AccountRuntime

    /// Starts a process runtime over `unit` that uses `agent.sqlite` as `agentStatus` says and returns once it owns
    /// `account`, with the account's homeserver time known.
    static func start(_ unit: RuntimeUnit, account: RegisteredAccount, agentStatus: AgentStatusAccess = .none) async throws -> PolicyLaunch {
        let runtime = try unit.processRuntime(agentStatus: agentStatus)
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = unit.environment.time.activity.root("test.process") { await runtime.run() }
        await recorder.waitForOwning()
        guard let owner = await runtime.coordinator.runtime(of: account.key) else {
            await runtime.quit(.terminating)
            await running.value
            throw PolicyLaunchError.notOwned
        }
        await owner.context.homeserverClock.observe(now)
        return PolicyLaunch(runtime: runtime, running: running, owner: owner)
    }

    /// Ends the launch as quitting the app does.
    func quit() async {
        await runtime.quit(.terminating)
        await running.value
    }

    /// Confirms the identity gate, joins every room of `rooms` (encrypted, its history visibility `visibility`) with
    /// `peer` joined, lists `device` of `peer` with an Olm session to it, and marks the lists of the account's user and
    /// `peer` fresh, so a share needs no request.
    func seed(rooms: [RoomId], peer: UserId, device: DeviceId, visibility: String = "shared") async throws {
        let me = await owner.context.user
        let identity = try Curve25519PrivateKey.generate().publicKey
        let oneTimeKey = try Curve25519PrivateKey.generate().publicKey
        let signing = try Ed25519PrivateKey.generate().publicKey
        let deltas = try rooms.map { room in try Self.joined(room, members: [me, peer], creator: peer, visibility: visibility) }
        let ingest = RoomStateIngest(account: me)
        try await write { txn throws(StoreFailure) in
            try IdentityBindingStore.confirmGate(in: &txn)
            for delta in deltas {
                try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                    _ = try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
                }
            }
            try txn.execute(PolicyDeviceInsert.insert, Parameters(try txn.intern(peer), device.rawValue, signing.bytes, identity.bytes), effect: .bookkeeping)
            guard case .found(let account) = try OlmAccountStore.account(in: txn),
                case .established = try OlmSessionManager.establish(with: identity, oneTimeKey: oneTimeKey, account: account, in: &txn)
            else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "no Olm session with the peer's device"))
            }
            for user in [me, peer] {
                let nid = try txn.intern(user)
                _ = try TrackedUserStore.track(user, nid: nid, in: &txn)
                guard case .found(let record) = try TrackedUserStore.user(nid, in: txn) else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the user is not tracked"))
                }
                _ = try TrackedUserStore.recordQueried(PendingQuery(nid: nid, user: user, generation: record.generation), validation: .at(Self.now), in: &txn)
            }
        }
    }

    /// Submits `setSharingPolicy` with `change` through the account's inbox submitter, as the settings do, and runs the
    /// runtime's importer over the inbox, so the command has been handled (or left waiting) when it returns.
    func set(_ change: SharingPolicyChange) async throws {
        _ = try await owner.submitter.submit(try Command(SharingPolicyCommand(change), lane: .independent, origin: .ui))
        let importer = await owner.owner.importer
        _ = try await importer.importPending()
    }

    /// What the runtime's encryption service plans for the next send in `room`: the outcome of `prepareShares`, in one
    /// transaction of the owner's writer.
    func prepare(_ room: RoomId) async throws -> PolicyOutcome {
        let encryption = await owner.owner.assembly.services.encryption
        let preparation = try await write { txn throws(StoreFailure) in
            try encryption.prepareShares(room: room, purpose: .roomEvent, send: IntentID.random(), in: &txn)
        }
        guard case .ready(_, _, let outcome) = preparation else {
            throw PolicyLaunchError.notReady(preparation)
        }
        return outcome
    }

    /// Runs `body` in one write of the owner's writer.
    @discardableResult
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await owner.writer.write(.commandImport(TraceID.random()), context: RuntimeUnit.context, body).value
    }

    /// The join of `room` by `members` that `creator` created, encrypted with history visibility `visibility`, with
    /// each of `invited` invited by the first member, all state known; its event IDs carry the room's local part, since
    /// an event ID names one event across rooms.
    static func joined(_ room: RoomId, members: [UserId], creator: UserId, visibility: String, invited: [UserId] = []) throws -> RoomDelta {
        let tag = room.rawValue.dropFirst().prefix { $0 != ":" }
        var state = [
            #"{"event_id":"$create-\#(tag)","type":"m.room.create","state_key":"","sender":"\#(creator.rawValue)","origin_server_ts":1700000000000,"content":{"room_version":"11"}}"#,
            #"{"event_id":"$encryption-\#(tag)","type":"m.room.encryption","state_key":"","sender":"\#(creator.rawValue)","origin_server_ts":1700000000000,"content":{"algorithm":"m.megolm.v1.aes-sha2"}}"#,
            #"{"event_id":"$visibility-\#(tag)","type":"m.room.history_visibility","state_key":"","sender":"\#(creator.rawValue)","origin_server_ts":1700000000000,"content":{"history_visibility":"\#(visibility)"}}"#,
        ]
        for (index, user) in members.enumerated() {
            state.append(
                #"{"event_id":"$member\#(index)-\#(tag)","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000000000,"content":{"membership":"join"}}"#
            )
        }
        for (index, user) in invited.enumerated() {
            let inviter = members.first ?? creator
            state.append(
                #"{"event_id":"$invite\#(index)-\#(tag)","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(inviter.rawValue)","origin_server_ts":1700000000001,"content":{"membership":"invite"}}"#
            )
        }
        let events = try state.map { json in TimelineEvent.decode(try JSONDocument.parse(Array(json.utf8)).root, room: .container(room)) }
        return RoomDelta(
            room: room, section: .join,
            state: .after(StateBlock(events: events), scope: .complete(types: StateTypeSelection(types: .all, members: .complete))),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
    }
}

/// Why a launch step failed.
enum PolicyLaunchError: Error {
    /// The runtime announced ownership but holds no runtime of the account.
    case notOwned
    /// `prepareShares` returned this instead of `ready`.
    case notReady(SharePreparation)
}

/// Inserts a listed device of another user with placeholder signed bytes, as an applied query lists one.
private enum PolicyDeviceInsert: StoreStatement {
    /// The insert.
    case insert

    /// User, device ID, Ed25519 and Curve25519 bytes.
    typealias Bindings = Parameters<UserNid, String, [UInt8], [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO device (user_nid, device_id, ed25519, curve25519, signed_json, listing, conflict, first_seen_seq)
        VALUES (?, ?, ?, ?, CAST('{}' AS BLOB), 1, 1, 1)
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

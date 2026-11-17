import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestTime
import FabricWork
import Foundation
import Synchronization

/// One Fabric device (W4.1's `CoreDevice`) with the encryption service of W6.2 over room facts the test scripts,
/// a homeserver clock the test sets, and bounds of zero, so no wait of `prepareShares` holds a test up unless
/// the test is about it. `CompleteSharesKind` is registered beside the E2EE core kinds.
struct EncryptionUnit: Sendable {
    /// The E2EE core device.
    let core: CoreDevice
    /// The room facts the test scripts.
    let facts: ScriptedRoomFacts
    /// The homeserver clock the test sets.
    let clock: SettableHomeserverClock
    /// The context the service and its share completion are built from.
    let context: EncryptionContext
    /// The service under test.
    let service: EncryptionService
    /// The ingest, for membership changes.
    let ingest: CryptoIngest

    /// The device's own user.
    var user: UserId { core.own.user }

    /// A device whose room `room` is encrypted under `parameters`, with `members` joined and alice herself
    /// joined, at homeserver time `now`, sharing under `policy` (owner decision 15: a unit names its policy; the
    /// default here shares with users who publish no identity, as most cases' peers do).
    static func create(
        room: RoomId, members: [UserId] = [], parameters: RoomEncryptionParameters = .megolm, now: ServerInstant = .start,
        policy: any SharingPolicySource = FixedSharingPolicy(.crossSignedOrIdentityless)
    ) async throws -> EncryptionUnit {
        let core = try await CoreDevice.create(sender: ToDeviceServer(), oneTimeKeys: 5)
        let facts = ScriptedRoomFacts(own: core.own.user)
        facts.set(room: room, encryption: .encrypted(parameters, downgrade: .none), joined: [core.own.user] + members)
        let clock = SettableHomeserverClock(now)
        let context = EncryptionContext(
            device: core.own, facts: facts, policy: policy, homeserverClock: clock, time: ManualTimeSource().timeSource, bounds: ShareBounds(deviceLists: .zero, olmSessions: .zero))
        var kinds = core.kinds
        try kinds.register(CompleteSharesKind(context: context, creator: IntentCreator(kinds: kinds)))
        let creator = IntentCreator(kinds: kinds)
        let unit = EncryptionUnit(
            core: core, facts: facts, clock: clock, context: context, service: EncryptionService(context: context, creator: creator),
            ingest: CryptoIngest(device: core.own, creator: creator, sources: .detached))
        try await unit.markListsFresh([core.own.user] + members)
        try await unit.core.write { txn throws(StoreFailure) in try txn.execute(UnitIntentWipe.all, NoBindings(), effect: .bookkeeping) }
        return unit
    }

    /// `prepareShares` in one transaction.
    func prepare(_ room: RoomId, purpose: SendPurpose = .roomEvent, send: IntentID) async throws -> SharePreparation {
        let service = self.service
        return try await core.write { txn throws(StoreFailure) in try service.prepareShares(room: room, purpose: purpose, send: send, in: &txn) }
    }

    /// `encrypt` in one transaction, its typed failure as a value.
    func encrypt(_ content: OutgoingContent, in room: RoomId, with session: OutboundSessionRef) async throws -> EncryptAttempt {
        let service = self.service
        return try await core.write { txn throws(StoreFailure) in
            do throws(EncryptFailure) {
                return .encrypted(
                    try service.encrypt(room: room, purpose: .roomEvent, content: content, prepared: session, in: &txn))
            } catch {
                switch error {
                case .sessionReplaced: return .sessionReplaced
                case .store(let failure): throw failure
                }
            }
        }
    }

    /// The session `prepareShares` returned, or a failure naming what it returned instead.
    func preparedSession(_ room: RoomId, purpose: SendPurpose = .roomEvent, send: IntentID) async throws -> OutboundSessionRef {
        let preparation = try await prepare(room, purpose: purpose, send: send)
        guard case .ready(let session, _, _) = preparation else {
            throw EncryptionUnitError.notReady(preparation)
        }
        return session
    }

    /// The room's outbound session as stored, with its retirement mark.
    func storedSession(of room: RoomId) async throws -> StoredSessionView {
        try await core.read { txn throws(StoreFailure) in
            guard case .interned(let nid) = try txn.lookup(room), case .found(let stored) = try OutboundMegolmStore.session(for: nid, in: txn)
            else {
                return .none
            }
            return .session(id: stored.sessionId.value, retirement: stored.retirement, messages: stored.messages)
        }
    }

    /// The own inbound copy of `session` exported at index 0, as vodozemac imports it.
    func exportedOwnCopy(of session: OutboundSessionRef) async throws -> String {
        let key = try FabricCrypto.MegolmSessionId(signingKey: Ed25519PublicKey(base64: session.sessionId.rawValue))
        return try await core.read { txn throws(StoreFailure) in
            guard case .found(let stored) = try InboundMegolmStore.session(key, in: txn) else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "no own inbound copy"))
            }
            guard let exported = try? Megolm.export(stored.state, at: MessageIndex(0)) else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "no export at 0"))
            }
            return String(decoding: exported.base64.withSecretBytes { $0 }, as: UTF8.self)
        }
    }

    /// Adds a listed device of `user` with fresh keys and an outbound Olm session to it, as a claim leaves it.
    func addDeviceWithSession(_ device: DeviceId, of user: UserId) async throws {
        let identity = try Curve25519PrivateKey.generate().publicKey
        let oneTimeKey = try Curve25519PrivateKey.generate().publicKey
        let signing = try Ed25519PrivateKey.generate().publicKey
        try await core.write { txn throws(StoreFailure) in
            let nid = try txn.intern(user)
            try txn.execute(
                UnitDeviceInsert.insert, Parameters(nid, device.rawValue, signing.bytes, identity.bytes), effect: .bookkeeping)
            guard case .found(let account) = try OlmAccountStore.account(in: txn),
                case .established = try OlmSessionManager.establish(with: identity, oneTimeKey: oneTimeKey, account: account, in: &txn)
            else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "no session"))
            }
        }
    }

    /// Marks `device` of `user` deleted, as a `/keys/query` that no longer lists it does.
    func deleteDevice(_ device: DeviceId, of user: UserId) async throws {
        try await core.write { txn throws(StoreFailure) in
            _ = try DeviceStore.markUnlisted(user, user: try txn.intern(user), keeping: [], in: &txn)
        }
    }

    /// Publishes a valid master key for `user`, which makes the default policy withhold from devices the user
    /// did not cross-sign.
    func publishIdentity(of user: UserId) async throws {
        let master = try Ed25519PrivateKey.generate().publicKey
        try await core.write { txn throws(StoreFailure) in
            try txn.execute(UnitIdentityInsert.insert, Parameters(try txn.intern(user), master.bytes), effect: .bookkeeping)
        }
    }

    /// The shares of `session`, by device ID, as state codes.
    func shareStates(of session: OutboundSessionRef) async throws -> [String: Int64] {
        try await core.read { txn throws(StoreFailure) in
            Dictionary(uniqueKeysWithValues: try txn.query(UnitShareQuery.ofSession, session.sessionId.rawValue).map { ($0.device, $0.state) })
        }
    }

    /// Applies a membership change of room `room` through `CryptoIngest`, as DC's batch does in step 5.
    func applyMembership(_ changes: MembershipChanges, room: RoomId) async throws {
        let ingest = self.ingest
        try await core.write { txn throws(StoreFailure) in try ingest.applyMembershipChanges(changes, room: room, in: &txn) }
    }

    /// Marks every outbound session retiring, as the identity gate's boot-session transaction does (EI 1.7).
    func markAllRetiring() async throws {
        try await core.write { txn throws(StoreFailure) in try OutboundMegolmStore.markAllRetiring(in: &txn) }
    }

    /// The payloads of every queued `e2ee.sendToDevice` intent, oldest first.
    func toDevicePayloads() async throws -> [SendToDevicePayload] {
        try await core.read { txn throws(StoreFailure) in
            var payloads: [SendToDevicePayload] = []
            for row in try txn.query(UnitToDeviceIntents.all, NoBindings()) {
                if case .found(let payload) = try IntentRecords.payload(of: row.id, as: SendToDeviceKind.self, in: txn) {
                    payloads.append(payload)
                }
            }
            return payloads
        }
    }

    /// Marks the lists of `users` tracked and fresh, as an applied query leaves them.
    func markListsFresh(_ users: [UserId]) async throws {
        try await core.write { txn throws(StoreFailure) in
            for user in users {
                let nid = try txn.intern(user)
                _ = try TrackedUserStore.track(user, nid: nid, in: &txn)
                guard case .found(let record) = try TrackedUserStore.user(nid, in: txn) else {
                    continue
                }
                _ = try TrackedUserStore.recordQueried(
                    PendingQuery(nid: nid, user: user, generation: record.generation), validation: .at(.start), in: &txn)
            }
        }
    }
}

/// What one encrypt attempt did.
enum EncryptAttempt: Sendable, Equatable {
    /// The ciphertext.
    case encrypted(EncryptedContent)
    /// The prepared session was replaced or is retiring.
    case sessionReplaced
}

/// A room's outbound session as the tests compare it.
enum StoredSessionView: Sendable, Equatable {
    /// No session.
    case none
    /// The session, its mark and its message count.
    case session(id: String, retirement: SessionRetirement, messages: Int64)
}

/// Why the unit helper stopped.
enum EncryptionUnitError: Error {
    /// `prepareShares` returned this instead of `ready`.
    case notReady(SharePreparation)
}

/// The start of the tests' homeserver time.
extension ServerInstant {
    /// 2025-10-09, an arbitrary fixed instant.
    static let start = ServerInstant(milliseconds: 1_760_000_000_000)
}

/// Default Megolm parameters.
extension RoomEncryptionParameters {
    /// `m.megolm.v1.aes-sha2` with the spec's default limits.
    static let megolm = RoomEncryptionParameters(algorithm: .megolmV1, period: .specDefault, messages: .specDefault)
}

/// Room facts the test sets per room.
final class ScriptedRoomFacts: RoomFactsSource {
    /// The account's own user.
    private let own: UserId
    /// Facts per room.
    private let rooms = Mutex<[RoomId: ScriptedRoom]>([:])

    /// Facts of an account `own` that knows no room.
    init(own: UserId) {
        self.own = own
    }

    /// Sets a room's encryption and joined members, with alice joined and shared history.
    func set(room: RoomId, encryption: RoomEncryptionFact, joined: [UserId]) {
        rooms.withLock {
            $0[room] = ScriptedRoom(
                encryption: encryption, recipients: .known(ShareRecipients(joined: joined, invited: [])), visibility: .known(.shared),
                membership: .known(.joined))
        }
    }

    /// Changes a room's facts.
    func update(_ room: RoomId, _ change: (inout ScriptedRoom) -> Void) {
        rooms.withLock { rooms in
            guard var facts = rooms[room] else {
                return
            }
            change(&facts)
            rooms[room] = facts
        }
    }

    /// The scripted encryption.
    func encryption(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomEncryptionFact {
        rooms.withLock { $0[room]?.encryption ?? .unknown }
    }

    /// The scripted encryption.
    func encryption(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RoomEncryptionFact {
        rooms.withLock { $0[room]?.encryption ?? .unknown }
    }

    /// The scripted recipients.
    func recipients(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<ShareRecipients> {
        rooms.withLock { $0[room]?.recipients ?? .unknown(.notYetLoaded) }
    }

    /// The scripted visibility.
    func historyVisibility(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<HistoryVisibility> {
        rooms.withLock { $0[room]?.visibility ?? .unknown(.notYetLoaded) }
    }

    /// The scripted membership.
    func ownMembership(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<OwnRoomMembership> {
        rooms.withLock { $0[room]?.membership ?? .unknown(.notYetLoaded) }
    }

    /// No refresh: these fixed facts never leave a room waiting for one.
    func pendingStateRefresh(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> IntentID? {
        nil
    }
}

/// One room's scripted facts.
struct ScriptedRoom: Sendable {
    /// The encryption state.
    var encryption: RoomEncryptionFact
    /// The recipients.
    var recipients: Knowledge<ShareRecipients>
    /// The history visibility.
    var visibility: Knowledge<HistoryVisibility>
    /// Alice's membership.
    var membership: Knowledge<OwnRoomMembership>
}

/// A homeserver clock the test sets, which can also lose the time as a relaunch does.
final class SettableHomeserverClock: HomeserverClock {
    /// The current instant, or unknown after `forget`.
    private let instant: Mutex<Knowledge<ServerInstant>>

    /// A clock at `start`.
    init(_ start: ServerInstant) {
        instant = Mutex(.known(start))
    }

    /// Moves a known clock by `duration`.
    func advance(by duration: Duration) {
        instant.withLock { value in
            if case .known(let current) = value {
                value = .known(current.advanced(by: duration))
            }
        }
    }

    /// Loses the time, as a relaunch before the first response with a `Date` has.
    func forget() {
        instant.withLock { $0 = .unknown(.notYetLoaded) }
    }

    /// Learns the time `observed`, as a response's `Date` tells it.
    func observe(_ observed: ServerInstant) {
        instant.withLock { $0 = .known(observed) }
    }

    /// The instant, or unknown.
    func now() -> Knowledge<ServerInstant> {
        instant.withLock { $0 }
    }
}

/// Inserts a listed device with placeholder signed bytes.
private enum UnitDeviceInsert: StoreStatement {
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

/// Inserts a valid master key.
private enum UnitIdentityInsert: StoreStatement {
    /// The insert.
    case insert

    /// User and public key.
    typealias Bindings = Parameters<UserNid, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO cross_signing_key (user_nid, usage, public_key, signed_json, validity) VALUES (?, 1, ?, CAST('{}' AS BLOB), 1)"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// One intent ID.
struct UnitIntentID: Sendable, SQLRowDecodable {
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

/// Reads the queued to-device intents.
private enum UnitToDeviceIntents: StoreQuery {
    /// Every one, oldest first.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One ID.
    typealias Row = UnitIntentID

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE kind = 'e2ee.sendToDevice' ORDER BY rowid" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// Removes every intent the setup queued.
private enum UnitIntentWipe: StoreStatement {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM intent" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// One share's device and state.
struct UnitShareRow: Sendable, SQLRowDecodable {
    /// The device ID.
    let device: String
    /// The state code.
    let state: Int64

    /// Decodes `device_id, state`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        device = try row.text(0)
        state = try row.int64(1)
    }
}

/// Reads one session's shares.
private enum UnitShareQuery: StoreQuery {
    /// By session.
    case ofSession

    /// The session ID.
    typealias Bindings = String
    /// One share.
    typealias Row = UnitShareRow

    /// The SQL.
    var sql: StaticString { "SELECT device_id, state FROM key_share WHERE session_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

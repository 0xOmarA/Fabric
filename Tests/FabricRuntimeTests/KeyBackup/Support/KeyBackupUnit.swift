import FabricAPI
import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricWork

/// A bound crypto store for the key-backup unit tests (EI 1.12, 1.27): the backup state, held keys, the bootstrap
/// checklist and the live intents, read and written in single transactions of the store's writer.
struct KeyBackupUnit {
    /// The store.
    let bound: BoundStore
    /// This device.
    let own: OwnDevice
    /// A registry holding `ReadBackupVersionKind`, so a preference change can ask for the version.
    let kinds: IntentKindRegistry

    /// A fresh store whose device is `own`, knowing one room, so a restore has a room to fetch.
    static func make() async throws -> KeyBackupUnit {
        let bound = try await CryptoStore.bound()
        let room = try RoomId("!backup:fabric.test")
        try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in _ = try txn.intern(room) }
        let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("FIXTUREDEV"), account: bound.fixture.store.account)
        var kinds = IntentKindRegistry()
        try kinds.register(ReadBackupVersionKind(device: own, sender: UnreachableServer()))
        return KeyBackupUnit(bound: bound, own: own, kinds: kinds)
    }

    /// Runs `body` in one write.
    @discardableResult
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await CryptoStore.write(bound.writer, body).value
    }

    /// The backup state.
    func state() async throws -> BackupState {
        try await write { txn throws(StoreFailure) in try BackupStateStore.current(in: txn) }
    }

    /// The number of live `e2ee.readBackupVersion` intents.
    func versionReads() async throws -> Int64 {
        try await write { txn throws(StoreFailure) in try txn.query(LiveIntentsOfKind.count, ReadBackupVersionKind.id.rawValue).first ?? 0 }
    }

    /// The held backup key's source, when one is held.
    func heldBackupKeySource() async throws -> KeySource? {
        try await write { txn throws(StoreFailure) -> KeySource? in
            guard case .found(let key) = try PrivateKeyStore.key(.backupDecryption, in: txn) else {
                return nil
            }
            return key.source
        }
    }

    /// The `backupDecided` row's state.
    func backupDecided() async throws -> BootstrapState? {
        try await write { txn throws(StoreFailure) in try DeviceBootstrap.rows(in: txn).first { $0.item == .backupDecided }?.state }
    }

    /// Stores `key` as this device's backup key from `source`.
    func hold(_ key: BackupPrivateKey, source: KeySource) async throws {
        let material = try PrivateKeyMaterial(key.key.secret)
        let publicKey = key.publicKey.bytes
        try await write { txn throws(StoreFailure) in
            try PrivateKeyStore.store(material, as: .backupDecryption, publicKey: publicKey, source: source, in: &txn)
        }
    }

    /// Records version `name`, whose `auth_data` names `key`'s public half, as read with `trust`.
    func read(version name: String, of key: BackupPrivateKey, trust: BackupTrustCode) async throws {
        let version = try Self.version(name, of: key)
        try await write { txn throws(StoreFailure) in try BackupStateStore.recordRead(.known(version), trust: trust, in: &txn) }
    }

    /// Version `name` whose `auth_data` names `key`'s public half.
    static func version(_ name: String, of key: BackupPrivateKey) throws -> KnownBackupVersion {
        try KnownBackupVersion(version: try BackupVersion(name), rawAuthData: authData(of: key).encoded())
    }

    /// The unsigned `auth_data` of a version opened by `key`.
    static func authData(of key: BackupPrivateKey) -> JSONValue {
        .object(JSONObject(members: [JSONObject.Member(key: "public_key", value: .string(key.publicKey.base64))]))
    }

    /// `m.key_backup` events with the given contents, in order, as a sync batch's account data delivers them.
    static func keyBackupEvents(_ contents: [String]) throws -> [Decoded<AccountDataEvent>] {
        try contents.map { content in
            Decoded<AccountDataEvent>.decode(from: try JSONDocument.parse(Array(#"{"type":"m.key_backup","content":\#(content)}"#.utf8)).root)
        }
    }
}

/// Counts the live intents of one kind.
private enum LiveIntentsOfKind: StoreQuery {
    /// The count.
    case count

    /// The kind.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL; states 1 to 3 are pending, awaiting observation and parked.
    var sql: StaticString { "SELECT count(*) FROM intent WHERE kind = ? AND state IN (1, 2, 3)" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

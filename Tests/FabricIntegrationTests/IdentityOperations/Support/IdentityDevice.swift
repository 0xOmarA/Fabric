import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import FabricWork
import Foundation

/// One Fabric device with W8.2's identity operations against a real homeserver: its store, the key upload and
/// device-list kinds, `e2ee.identityOperation` over DC's real shared-document editor, the backup jobs as a double,
/// an intent engine run on demand, and test-side mirrors of what sync would store (secret storage's account
/// data, `backup_state`), as DC's batch applier and W8.3's version reader will.
final class IdentityDevice: Sendable {
    /// The device.
    let own: OwnDevice
    /// Its store.
    let store: E2EEStore
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// The backup jobs' double.
    let jobs: BackupJobDouble
    /// The sender every kind uses.
    let sender: InterleavingSender

    /// A device from its parts.
    private init(own: OwnDevice, store: E2EEStore, kinds: IntentKindRegistry, jobs: BackupJobDouble, sender: InterleavingSender) {
        self.own = own
        self.store = store
        self.kinds = kinds
        self.jobs = jobs
        self.sender = sender
    }

    /// A device of `account` sending through `sender`, with its keys uploaded and its own device list fetched;
    /// `enableBackup` awaits a concurrent winner's key with `winnerKeyWait`.
    static func create(
        user: UserId, device: DeviceId, account: AccountKey, sender: InterleavingSender, winnerKeyWait: WinnerKeyWait
    ) async throws -> IdentityDevice {
        let own = OwnDevice(user: user, device: device, account: account)
        let store = try await E2EEStore.create(account: account)
        var kinds = IntentKindRegistry()
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: ImmediateCustody()))
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        let jobs = BackupJobDouble()
        let context = IdentityOperationContext(
            device: own, sender: sender, editing: SharedDocumentSecretEditor(editor: SharedDocumentEditor(account: user, accountKey: account, sender: sender)),
            backupJobs: jobs, progress: BackupRowWaiter(readers: store.readers, feed: store.feed, time: .system), creator: IntentCreator(kinds: kinds),
            winnerKeyWait: winnerKeyWait)
        try kinds.register(IdentityOperationsKind(context: context))
        let created = IdentityDevice(own: own, store: store, kinds: kinds, jobs: jobs, sender: sender)
        let keys = KeyMaintenance(creator: IntentCreator(kinds: kinds))
        _ = try await store.write { txn throws(StoreFailure) in try keys.createAccount(for: own, in: &txn) }
        try await created.settle()
        try await created.refreshOwnKeys()
        return created
    }

    /// Starts `prepared` and runs it until it settles, parks, or the engine stops at a crash point.
    func perform(_ prepared: PreparedIdentityOperation) async throws -> OperationRun {
        let id = try await start(prepared)
        return OperationRun(id: id, outcome: try await drive(id))
    }

    /// Starts `prepared` without running it.
    func start(_ prepared: PreparedIdentityOperation) async throws -> IntentID {
        let operations = IdentityOperations(kinds: kinds)
        return try await store.write { txn throws(StoreFailure) in try operations.start(prepared, in: &txn) }
    }

    /// Runs the engine until `id` settles, parks or the engine stops, then lets the other live intents (the own
    /// device-list query an identity change asks for) settle.
    func drive(_ id: IntentID, timeout: Duration = .seconds(120)) async throws -> IntentOutcome {
        let engine = makeEngine()
        let task = Task { try await engine.run() }
        defer { task.cancel() }
        let outcome = try await Deadline.await(timeout, "identity operation settles") { await engine.handle(for: id).outcome() }
        if case .engineStopped = outcome {
            task.cancel()
            _ = await task.result
            return outcome
        }
        while let next = try await store.read({ txn throws(StoreFailure) in try txn.query(LiveIntentProbe.live, NoBindings()) }).first,
            next.id != id
        {
            _ = try await Deadline.await(timeout, "intent \(next.kind) settles") { await engine.handle(for: next.id).outcome() }
        }
        task.cancel()
        _ = await task.result
        return outcome
    }

    /// The UIA challenge parked operation `id` waits on.
    func challenge(of id: IntentID) async throws -> UIAChallenge? {
        try await store.read { txn throws(StoreFailure) in
            guard case .found(let payload) = try IntentRecords.payload(of: id, as: IdentityOperationsKind.self, in: txn) else {
                return nil
            }
            return payload.pendingChallenge
        }
    }

    /// Answers operation `id`'s password prompt with `password` and runs it on.
    func answer(_ id: IntentID, password: String) async throws -> IntentOutcome {
        guard let challenge = try await challenge(of: id) else {
            throw IdentityDeviceError.notWaitingForAuthentication
        }
        let auth = UIAAuthData(session: challenge.session, stage: .password(identifier: .user(own.user.rawValue), password: Passphrase(password)))
        let operations = IdentityOperations(kinds: kinds)
        let reply = try await store.write { txn throws(StoreFailure) in try operations.provideAuthentication(auth, to: id, in: &txn) }
        guard case .resumed = reply else {
            throw IdentityDeviceError.notWaitingForAuthentication
        }
        return try await drive(id)
    }

    /// Runs the engine until no E2EE intent is live.
    func settle(timeout: Duration = .seconds(120)) async throws {
        let engine = makeEngine()
        let task = Task { try await engine.run() }
        defer { task.cancel() }
        while let next = try await store.read({ txn throws(StoreFailure) in try txn.query(LiveIntentProbe.live, NoBindings()) }).first {
            let outcome = try await Deadline.await(timeout, "intent \(next.kind) settles") { await engine.handle(for: next.id).outcome() }
            if case .engineStopped = outcome {
                throw E2EEDeviceError.engineStopped(next.kind)
            }
            if case .parked = outcome {
                break
            }
        }
        task.cancel()
        _ = await task.result
    }

    /// Asks for the own device list again and applies the answer (what `device_lists.changed` would trigger).
    func refreshOwnKeys() async throws {
        let tracker = DeviceTracker(creator: IntentCreator(kinds: kinds))
        let user = own.user
        try await store.write { txn throws(StoreFailure) in
            if try tracker.track([user], in: &txn) == 0 {
                try tracker.markDirty([user], in: &txn)
            }
        }
        try await settle()
    }

    /// Mirrors the own published cross-signing keys into the store as a `/keys/query` application would, without
    /// running the engine (which would also resume a stopped identity operation).
    func mirrorOwnKeys(from instance: TuwunelInstance, as account: TestAccount) async throws {
        let user = own.user
        let response = try await instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/keys/query", body: ["device_keys": [JSONKey(user.rawValue): .array([])]]),
            as: account
        ).requiring(status: 200..<300, path: "keys/query")
        let root = try response.document().root
        let listed = ListedCrossSigningKeys(
            master: try root["master_keys"]?[JSONKey(user.rawValue)].map { try CrossSigningKeyObject(json: $0) },
            selfSigning: try root["self_signing_keys"]?[JSONKey(user.rawValue)].map { try CrossSigningKeyObject(json: $0) },
            userSigning: try root["user_signing_keys"]?[JSONKey(user.rawValue)].map { try CrossSigningKeyObject(json: $0) })
        try await store.write { txn throws(StoreFailure) in
            try CrossSigningKeys.store(listed, of: user, nid: try txn.intern(user), in: &txn)
        }
    }

    /// Mirrors secret storage's account data and `m.key_backup` from the server into the store, as sync would.
    func mirrorAccountData(from instance: TuwunelInstance, as account: TestAccount) async throws {
        var documents: [String: JSONObject?] = [:]
        let fixed = ["m.secret_storage.default_key", "m.key_backup", "m.megolm_backup.v1"] + SecretName.crossSigning.map(\.wireValue)
        for type in fixed {
            documents[type] = try await Self.accountData(type, from: instance, as: account)
        }
        var ids = Set<String>()
        if case .some(.some(let pointer)) = documents["m.secret_storage.default_key"], case .some(.string(let id)) = pointer["key"] {
            ids.insert(id)
        }
        for name in SecretName.held.map(\.wireValue) {
            if case .some(.some(let content)) = documents[name], case .some(.object(let map)) = content["encrypted"] {
                ids.formUnion(map.members.map(\.key.rawValue))
            }
        }
        for id in ids {
            documents["m.secret_storage.key.\(id)"] = try await Self.accountData("m.secret_storage.key.\(id)", from: instance, as: account)
        }
        let rows = documents
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(AccountDataMirror.clearSecretStorage, .none, effect: .bookkeeping)
            for (type, content) in rows {
                if let content {
                    try txn.execute(AccountDataMirror.upsert, .typeAndContent(type, JSONValue.object(content).encoded()), effect: .bookkeeping)
                }
            }
        }
    }

    /// Mirrors the server's current backup version into `backup_state`, as `e2ee.readBackupVersion` would.
    func mirrorBackupVersion(from instance: TuwunelInstance, as account: TestAccount) async throws {
        let response = try await instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/room_keys/version"), as: account)
        if response.status == 404 {
            try await store.write { txn throws(StoreFailure) in try BackupRows.recordAbsent(in: &txn) }
            return
        }
        let root = try response.requiring(status: 200..<300, path: "room_keys/version").document().root
        let version = try root.decode(BackupVersionID.self, at: "version")
        let authData = try root.decode(JSONObject.self, at: "auth_data")
        let current = try await store.read { txn throws(StoreFailure) in try BackupVersionReading.current(in: txn) }
        if case .known(let known) = current, known.version == version {
            return
        }
        try await store.write { txn throws(StoreFailure) in try BackupRows.record(version: version, authData: authData, in: &txn) }
    }

    /// The configuration verdict on the store as mirrored.
    func verdict() async throws -> CryptoConfigurationVerdict {
        let own = self.own
        return try await store.read { txn throws(StoreFailure) in
            CryptoConfigurationVerdict.judge(try AccountCryptoConfiguration.read(for: own, secretStorage: .loaded, in: txn))
        }
    }

    /// Where operation `id` stands.
    func status(_ id: IntentID) async throws -> IdentityOperationStatus {
        try await store.read { txn throws(StoreFailure) in try IdentityOperations.status(of: id, in: txn) }
    }

    /// The public halves of the private keys this device holds, Base64 by usage.
    func heldKeys() async throws -> [PrivateKeyUsage: String] {
        try await store.read { txn throws(StoreFailure) in
            var held: [PrivateKeyUsage: String] = [:]
            for usage in PrivateKeyUsage.allCases {
                if case .found(let key) = try PrivateKeyStore.key(usage, in: txn) {
                    held[usage] = Data(key.publicKey).base64EncodedString().replacingOccurrences(of: "=", with: "")
                }
            }
            return held
        }
    }

    /// Runs `body` in one write.
    @discardableResult
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await store.write(body)
    }

    /// The content of one global account-data document, `nil` for a 404.
    static func accountData(_ type: String, from instance: TuwunelInstance, as account: TestAccount) async throws -> JSONObject? {
        let user = account.userID.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? account.userID.rawValue
        let response = try await instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/user/\(user)/account_data/\(type)"), as: account)
        if response.status == 404 {
            return nil
        }
        return try response.requiring(status: 200..<300, path: "account_data").document().root.decode(JSONObject.self)
    }

    /// An engine over this device's store and kinds.
    private func makeEngine() -> IntentEngine {
        IntentEngine(writer: store.writer, readers: store.readers, feed: store.feed, kinds: kinds, conditions: AlwaysOnline(), time: .system, jitter: .none)
    }
}

/// One operation's run: its ID and how the engine left it.
struct OperationRun: Sendable {
    /// The operation.
    let id: IntentID
    /// The engine's outcome.
    let outcome: IntentOutcome
}

/// Mirrors account data into DC's table, as sync stores it.
enum AccountDataMirror: StoreStatement {
    /// Upserts one global document.
    case upsert
    /// Forgets the mirrored secret-storage documents before a new mirror.
    case clearSecretStorage

    /// Type and content, or none.
    typealias Bindings = AccountDataBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .upsert:
            """
            INSERT INTO account_data (scope, room_nid, type, content, decode, updated_commit) VALUES (1, -1, ?1, ?2, 1, 0)
            ON CONFLICT (scope, room_nid, type) DO UPDATE SET content = excluded.content
            """
        case .clearSecretStorage:
            """
            DELETE FROM account_data WHERE scope = 1 AND (type LIKE 'm.secret_storage.%' OR type LIKE 'm.cross_signing.%'
              OR type = 'm.megolm_backup.v1' OR type = 'm.key_backup')
            """
        }
    }

    /// `e2ee`, writing DC's table as the test's stand-in for sync.
    var module: SchemaModuleID { .e2ee }
}

/// What the mirror's statements bind.
enum AccountDataBindings: SQLBindable {
    /// No parameters.
    case none
    /// A type and its content bytes.
    case typeAndContent(String, [UInt8])

    /// Binds the parameters in order.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .none:
            break
        case .typeAndContent(let type, let content):
            try type.bind(to: &cursor)
            try content.bind(to: &cursor)
        }
    }
}

/// Why the device helper refused.
enum IdentityDeviceError: Error {
    /// The operation is not parked at its UIA prompt.
    case notWaitingForAuthentication
}

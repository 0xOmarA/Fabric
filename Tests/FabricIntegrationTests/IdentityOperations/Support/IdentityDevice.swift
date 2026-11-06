import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestTime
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
    /// The clocks of the device and the scenario's coordinator, which only `driver` moves.
    let time: ManualTimeSource
    /// Runs every engine of the device to its outcome and logs each advance of `time`.
    let driver: OutcomeDriver

    /// A device from its parts.
    private init(own: OwnDevice, store: E2EEStore, kinds: IntentKindRegistry, jobs: BackupJobDouble, sender: InterleavingSender, time: ManualTimeSource) {
        self.own = own
        self.store = store
        self.kinds = kinds
        self.jobs = jobs
        self.sender = sender
        self.time = time
        driver = OutcomeDriver(time: time)
    }

    /// A device of `account` sending through `sender` on `time`, with its keys uploaded and its own device list
    /// fetched; `enableBackup` awaits a concurrent winner's key with `winnerKeyWait`.
    static func create(
        user: UserId, device: DeviceId, account: AccountKey, sender: InterleavingSender, winnerKeyWait: WinnerKeyWait, time: ManualTimeSource
    ) async throws -> IdentityDevice {
        let own = OwnDevice(user: user, device: device, account: account)
        let store = try await E2EEStore.create(account: account, time: time.timeSource)
        var kinds = IntentKindRegistry()
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: ImmediateCustody()))
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        let jobs = BackupJobDouble()
        let context = IdentityOperationContext(
            device: own, sender: sender, editing: SharedDocumentSecretEditor(editor: SharedDocumentEditor(account: user, accountKey: account, sender: sender)),
            backupJobs: jobs, progress: BackupRowWaiter(readers: store.readers, feed: store.feed, time: time.timeSource),
            creator: IntentCreator(kinds: kinds), winnerKeyWait: winnerKeyWait)
        try kinds.register(IdentityOperationsKind(context: context))
        let created = IdentityDevice(own: own, store: store, kinds: kinds, jobs: jobs, sender: sender, time: time)
        let keys = KeyMaintenance(creator: IntentCreator(kinds: kinds))
        _ = try await store.write { txn throws(StoreFailure) in try keys.createAccount(for: own, in: &txn) }
        try await created.settle()
        try await created.refreshOwnKeys()
        return created
    }

    /// Every advance the device's drives made so far, oldest first.
    var advances: AdvanceLog {
        driver.advances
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

    /// Runs an engine until `id` settles, parks or the engine stops, and until the other live intents (the own
    /// device-list query an identity change asks for) settled too, through the driver: a retry timer or a backup-row
    /// bound is advanced past, anything else that leaves the device idle with the outcome open fails at once, or,
    /// with `stimulus` `.testCommits`, waits for the test's next write (a test that plays the backup jobs while this
    /// runs).
    func drive(_ id: IntentID, stimulus: DriveStimulus = .none) async throws -> IntentOutcome {
        let engine = makeEngine()
        let watch = await engine.watch(id)
        let mode: DriveMode =
            switch stimulus {
            case .none: .strict(OutcomeDriver.standardPassable)
            case .testCommits: .testCommits(store.feed.subscribeToEveryCommit())
            }
        let store = self.store
        return try await run(engine) {
            try await driver.drive("identity operation \(id) settles", mode: mode) { () async throws -> IntentOutcome? in
                guard let outcome = watch.settled else {
                    return nil
                }
                if case .engineStopped = outcome {
                    return outcome
                }
                let live = try await store.read { txn throws(StoreFailure) in try txn.query(LiveIntentProbe.live, NoBindings()) }
                return live.allSatisfy { $0.id == id } ? outcome : nil
            }
        }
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

    /// Runs an engine through the driver until no E2EE intent is live.
    func settle() async throws {
        let store = self.store
        _ = try await run(makeEngine()) {
            try await driver.drive("every live intent settles", mode: .strict(OutcomeDriver.standardPassable)) { () async throws -> Bool? in
                try await store.read { txn throws(StoreFailure) in try txn.query(LiveIntentProbe.live, NoBindings()) }.isEmpty ? true : nil
            }
        }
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
    func mirrorOwnKeys(from server: ScenarioServer, as account: TestAccount) async throws {
        let user = own.user
        let response = try await server.request(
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
    func mirrorAccountData(from server: ScenarioServer, as account: TestAccount) async throws {
        var documents: [String: JSONObject?] = [:]
        let fixed = ["m.secret_storage.default_key", "m.key_backup", "m.megolm_backup.v1"] + SecretName.crossSigning.map(\.wireValue)
        for type in fixed {
            documents[type] = try await Self.accountData(type, from: server, as: account)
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
            documents["m.secret_storage.key.\(id)"] = try await Self.accountData("m.secret_storage.key.\(id)", from: server, as: account)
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
    func mirrorBackupVersion(from server: ScenarioServer, as account: TestAccount) async throws {
        let response = try await server.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/room_keys/version"), as: account)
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
    static func accountData(_ type: String, from server: ScenarioServer, as account: TestAccount) async throws -> JSONObject? {
        let user = account.userID.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? account.userID.rawValue
        let response = try await server.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/user/\(user)/account_data/\(type)"), as: account)
        if response.status == 404 {
            return nil
        }
        return try response.requiring(status: 200..<300, path: "account_data").document().root.decode(JSONObject.self)
    }

    /// An engine over this device's store and kinds on the device's clocks.
    private func makeEngine() -> IntentEngine {
        IntentEngine(
            writer: store.writer, readers: store.readers, feed: store.feed, kinds: kinds, conditions: AlwaysOnline(), time: time.timeSource,
            jitter: .none)
    }

    /// Starts `engine`'s loop as a tracked task of the device's clocks, runs `body`, and stops the engine whatever
    /// `body` did.
    private func run<Value: Sendable>(_ engine: IntentEngine, _ body: () async throws -> Value) async throws -> Value {
        _ = try await engine.runUntilQuiescent()
        let result: Result<Value, any Error>
        do {
            result = .success(try await body())
        } catch {
            result = .failure(error)
        }
        await engine.stop()
        return try result.get()
    }
}

/// What a drive waits for when the device is idle with the outcome open and nothing to advance past.
enum DriveStimulus: Sendable {
    /// Nothing: the drive fails as stuck.
    case none
    /// The test's next write to the store (a backup job the test plays while the drive runs).
    case testCommits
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

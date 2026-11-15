import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricWork
import Foundation
import Testing

/// The security pane's recovery and backup actions as the production app runs them (spec "Server-side key backups" and
/// "Secret storage"; EI 1.26, 1.27; ES 1.8.11; the A50 repairs R034 and R196 and the A51 repair R062): `SecurityGateway`
/// over the shown account's owner, its identity operations run by that owner against scripted answers. Weaker oracle:
/// the answers are scripted as a spec-following server sends them, so these tests check what Fabric asks and writes, not
/// a server's behaviour.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SecurityRecoveryCompositionTests {
    /// `GET /room_keys/version`.
    static let versionPath = "/_matrix/client/v3/room_keys/version"
    /// The account's global account-data documents.
    static let accountData = "/_matrix/client/v3/user/\(AppScene.me.rawValue)/account_data/"

    /// The account-data writes of the account's secrets and backup settings: every `PUT` under `accountData` but the
    /// identity gate's own rollback marker, which the owner writes once at its start (EI 1.7).
    static func secretWrites(_ open: OpenWindow) -> [String] {
        open.scene.transport.paths(.put, prefix: accountData).filter { !$0.hasPrefix(AppScene.rollbackMarkerPrefix) }
    }

    /// A backup made by another client without secret storage: the user types its decryption key where the recovery key
    /// goes. It opens the current version, so it is held as entered by the user, the version is trusted by it, and the
    /// restore starts fetching rooms; nothing is written to secret storage. The restore's first fetch is awaited only
    /// once the key was accepted, so a refusal fails the test instead of waiting for a fetch that never comes.
    @Test func backupKeyEnteredAsRecoveryRestoresAndTrustsTheBackup() async throws {
        // Arrange
        let key = try BackupPrivateKey.generate()
        let open = try await Self.launch(version: key)
        let gateway = Self.gateway(open)

        // Act
        let result = await Self.perform(on: gateway, in: open, .enterRecovery(.recoveryKey(RecoveryKeyCodec.encode(key.key.secret))), consent: nil, responder: LateSheet())
        if result == .completed(.backupKeyAccepted) {
            await open.scene.transport.waitForRequests(1, .get, prefix: "/_matrix/client/v3/room_keys/keys/")
        }
        let backup = try await Self.backup(open)
        let writes = Self.secretWrites(open)
        await open.close()

        // Assert
        #expect(result == .completed(.backupKeyAccepted))
        #expect(backup == HeldBackup(source: .userEntry, trust: .keyMatchesTrustedKey))
        #expect(writes == [])
    }

    /// A backup key that opens no version the server has, typed as the recovery key of an account without secret storage,
    /// is refused as wrong input, and nothing is held.
    @Test func wrongBackupKeyIsRefused() async throws {
        // Arrange
        let open = try await Self.launch(version: try BackupPrivateKey.generate())
        let gateway = Self.gateway(open)
        let other = RecoveryKeyCodec.encode(try BackupPrivateKey.generate().key.secret)

        // Act
        let result = await Self.perform(on: gateway, in: open, .enterRecovery(.recoveryKey(other)), consent: nil, responder: LateSheet())
        let backup = try await Self.backup(open)
        await open.close()

        // Assert
        #expect(result == .refused(.recoveryInputWrong))
        #expect(backup == HeldBackup(source: nil, trust: .untrusted))
    }

    /// A recovery key that opens the account's secret storage still adopts the identity through secret storage (the
    /// server here publishes no identity, so the adoption ends `secretsDoNotMatchIdentity`), and is never taken for a
    /// backup key.
    @Test func secretStorageKeyStillGoesToAdoption() async throws {
        // Arrange
        let storage = SecretStorageKey.generate()
        let open = try await Self.launch(version: try BackupPrivateKey.generate()) { scene, account in
            try await Self.storeSecretStorage(describing: storage, in: account, of: scene)
            for secret in ["m.cross_signing.master", "m.cross_signing.self_signing", "m.cross_signing.user_signing", "m.megolm_backup.v1"] {
                scene.transport.answer(.get, Self.accountData + secret, status: 404, body: #"{"errcode":"M_NOT_FOUND","error":"no"}"#)
            }
            scene.transport.answer(.post, "/_matrix/client/v3/keys/query", status: 200, body: "{}")
        }
        let gateway = Self.gateway(open)

        // Act
        let result = await Self.perform(on: gateway, in: open, .enterRecovery(.recoveryKey(storage.recoveryKey)), consent: nil, responder: LateSheet())
        let backup = try await Self.backup(open)
        await open.close()

        // Assert
        #expect(result == .identityOperationEnded(.secretsDoNotMatchIdentity))
        #expect(backup.source == nil)
    }

    /// Turning backup off through the pane's gateway writes exactly `m.key_backup {"enabled": false}` with this device's
    /// mark, reads it back, and
    /// leaves the backup version alone; the local preference is disabled at once.
    @Test func disableBackupThroughTheGatewayWritesOnlyTheFlag() async throws {
        // Arrange
        let flag = Self.accountData + "m.key_backup"
        let open = try await Self.launch(version: try BackupPrivateKey.generate()) { scene, _ in
            scene.transport.answer(.get, flag, status: 200, body: #"{"enabled":true}"#)
            scene.transport.answer(.put, flag, status: 200, body: "{}")
            scene.transport.answer(.get, flag, status: 200, body: #"{"enabled":false}"#, onceStarted: .put, flag)
        }
        let gateway = Self.gateway(open)

        // Act
        let result = await Self.perform(on: gateway, in: open, .disableBackup, consent: nil, responder: LateSheet())
        let bodies = open.scene.transport.requests(.put, flag).map(\.body)
        let device = open.session.surface.account.deviceId
        let versionWrites = [HTTPMethod.post, .put, .delete].map { open.scene.transport.paths($0, prefix: Self.versionPath).count }
        let preference = try await Self.preference(open)
        await open.close()

        // Assert
        #expect(result.normalised == .completed(.done))
        #expect(bodies.map { try? JSONDocument.parse($0).root.decode(JSONValue.self) } == [["enabled": false, "app.fabric.disabled_by": .string(device.rawValue)]])
        #expect(versionWrites == [0, 0, 0])
        #expect(preference == .disabled)
    }

    /// Storing the held secrets needs the default key: the recovery key of another described key is refused before
    /// anything runs, and the default key's starts `changeRecoveryKey(.currentDefault)`, which refuses to write secret
    /// storage on a device that does not hold the published cross-signing keys (EI 1.26: secret storage is never written
    /// without them) and so writes nothing.
    @Test func storingHeldSecretsRunsTheReencryptionUnderTheDefaultKeyOnly() async throws {
        // Arrange
        let storage = SecretStorageKey.generate()
        let other = SecretStorageKey.generate()
        let open = try await Self.launch(version: try BackupPrivateKey.generate()) { scene, account in
            try await Self.storeSecretStorage(describing: storage, in: account, of: scene, also: other)
        }
        let gateway = Self.gateway(open)

        // Act
        let withOther = await Self.perform(on: gateway, in: open, .storeHeldSecrets(.recoveryKey(other.recoveryKey)), consent: nil, responder: LateSheet())
        let withDefault = await Self.perform(on: gateway, in: open, .storeHeldSecrets(.recoveryKey(storage.recoveryKey)), consent: nil, responder: LateSheet())
        let writes = Self.secretWrites(open)
        await open.close()

        // Assert
        #expect(withOther == .refused(.recoverySecretsUseOtherKey))
        #expect(withDefault == .identityOperationEnded(.crossSigningKeysNotHeld))
        #expect(writes == [])
    }

    /// Removing the other copies without the user's consent is a fault the gateway refuses before anything is written.
    @Test func removingOtherCopiesWithoutConsentWritesNothing() async throws {
        // Arrange
        let open = try await Self.launch(version: try BackupPrivateKey.generate())
        let gateway = Self.gateway(open)

        // Act
        let result = await Self.perform(on: gateway, in: open, .removeOtherCopies(.megolmBackupV1, [try SecretStorageKeyId("old")]), consent: nil, responder: LateSheet())
        let writes = Self.secretWrites(open)
        await open.close()

        // Assert
        #expect(result == .failed(.internalFault))
        #expect(writes == [])
    }

    /// With the user's consent to it, removing the other copies of the backup key puts `m.megolm_backup.v1` back with only
    /// its copy under the default key, reads it back, and ends done.
    @Test func removingOtherCopiesWithConsentKeepsOnlyTheDefaultKeysCopy() async throws {
        // Arrange
        let document = Self.accountData + "m.megolm_backup.v1"
        let kept = #"{"iv":"aaaaaaaaaaaaaaaaaaaaaa==","ciphertext":"a2VwdA","mac":"bWFjbWFjbWFjbWFjbWFjbWFjbWFjbWFjbWFjbWFjbWE="}"#
        let dropped = #"{"iv":"bbbbbbbbbbbbbbbbbbbbbb==","ciphertext":"b2xk","mac":"bWFjbWFjbWFjbWFjbWFjbWFjbWFjbWFjbWFjbWFjbWE="}"#
        let open = try await Self.launch(version: try BackupPrivateKey.generate()) { scene, _ in
            scene.transport.answer(.get, document, status: 200, body: #"{"encrypted":{"k1":\#(kept),"k2":\#(dropped)}}"#)
            scene.transport.answer(.put, document, status: 200, body: "{}")
            scene.transport.answer(.get, document, status: 200, body: #"{"encrypted":{"k1":\#(kept)}}"#, onceStarted: .put, document)
        }
        let gateway = Self.gateway(open)
        let consent = DestructiveConsent(confirming: .secretStorageCopies(open.session.surface.key))

        // Act
        let result = await Self.perform(on: gateway, in: open, .removeOtherCopies(.megolmBackupV1, [try SecretStorageKeyId("k2")]), consent: consent, responder: LateSheet())
        let bodies = open.scene.transport.requests(.put, document).map { try? JSONDocument.parse($0.body).root.decode(JSONValue.self) }
        let expected = try JSONDocument.parse(Array(#"{"encrypted":{"k1":\#(kept)}}"#.utf8)).root.decode(JSONValue.self)
        await open.close()

        // Assert
        #expect(result.normalised == .completed(.done))
        #expect(bodies == [expected])
    }

    /// Resetting the backup with the recovery key the user typed in Reset Key Backup…'s sheet: an entry that opens no
    /// described key, or one that opens a key other than the default, is refused before anything runs; the default key's
    /// entry runs the reset with that key as the one the new backup key is stored under, so a server whose default key
    /// changed meanwhile (`k2` here) ends it `concurrentRecoveryKeyChange` at its first read, as only a reset with an
    /// entered key ends. Nothing is created, deleted or written either way.
    @Test func resettingTheBackupWithTheRecoveryKeyRunsUnderTheDefaultKeyOnly() async throws {
        // Arrange
        let storage = SecretStorageKey.generate()
        let other = SecretStorageKey.generate()
        let open = try await Self.launch(version: try BackupPrivateKey.generate()) { scene, account in
            try await Self.storeSecretStorage(describing: storage, in: account, of: scene, also: other)
            scene.transport.answer(.get, Self.accountData + "m.secret_storage.default_key", status: 200, body: #"{"key":"k2"}"#)
        }
        let gateway = Self.gateway(open)
        let consent = DestructiveConsent(confirming: .keyBackup(open.session.surface.key))
        let wrong = RecoveryKeyCodec.encode(try BackupPrivateKey.generate().key.secret)

        // Act
        let withWrong = await Self.perform(on: gateway, in: open, .resetBackup(.recoveryKey(wrong)), consent: consent, responder: LateSheet())
        let withOther = await Self.perform(on: gateway, in: open, .resetBackup(.recoveryKey(other.recoveryKey)), consent: consent, responder: LateSheet())
        let withDefault = await Self.perform(on: gateway, in: open, .resetBackup(.recoveryKey(storage.recoveryKey)), consent: consent, responder: LateSheet())
        let versionWrites = [HTTPMethod.post, .put, .delete].map { open.scene.transport.paths($0, prefix: Self.versionPath).count }
        let writes = Self.secretWrites(open)
        await open.close()

        // Assert
        #expect(withWrong == .refused(.recoveryInputWrong))
        #expect(withOther == .refused(.recoverySecretsUseOtherKey))
        #expect(withDefault == .identityOperationEnded(.concurrentRecoveryKeyChange))
        #expect(versionWrites == [0, 0, 0])
        #expect(writes == [])
    }

    /// Re-encrypting under the default key with the key a secret is under: a wrong entry for that key is refused before
    /// anything runs; the right one first adopts the identity with it (the server here publishes no identity, so the
    /// adoption ends `secretsDoNotMatchIdentity` and the re-encryption never starts). Nothing is written either way.
    @Test func reencryptingWithTheOtherKeyAdoptsWithItFirst() async throws {
        // Arrange
        let storage = SecretStorageKey.generate()
        let other = SecretStorageKey.generate()
        let open = try await Self.launch(version: try BackupPrivateKey.generate()) { scene, account in
            try await Self.storeSecretStorage(describing: storage, in: account, of: scene, also: other)
            for secret in ["m.cross_signing.master", "m.cross_signing.self_signing", "m.cross_signing.user_signing", "m.megolm_backup.v1"] {
                scene.transport.answer(.get, Self.accountData + secret, status: 404, body: #"{"errcode":"M_NOT_FOUND","error":"no"}"#)
            }
            scene.transport.answer(.post, "/_matrix/client/v3/keys/query", status: 200, body: "{}")
        }
        let gateway = Self.gateway(open)
        let wrong = RecoveryKeyCodec.encode(try BackupPrivateKey.generate().key.secret)

        // Act
        let withWrongOther = await Self.perform(on: gateway, in: open, 
            .reencryptUnderDefault(defaultKey: .recoveryKey(storage.recoveryKey), otherKey: .recoveryKey(wrong), obtaining: .crossSigningMaster), consent: nil,
            responder: LateSheet())
        let withOther = await Self.perform(on: gateway, in: open, 
            .reencryptUnderDefault(defaultKey: .recoveryKey(storage.recoveryKey), otherKey: .recoveryKey(other.recoveryKey), obtaining: .crossSigningMaster),
            consent: nil, responder: LateSheet())
        let writes = Self.secretWrites(open)
        await open.close()

        // Assert
        #expect(withWrongOther == .refused(.recoveryInputWrong))
        #expect(withOther == .identityOperationEnded(.secretsDoNotMatchIdentity))
        #expect(writes == [])
    }

    /// Re-encrypting under the default key when the backup key is the secret under the older key (EI 1.28 step 12 c):
    /// the older key's entry adopts the backup key alone, reading `m.megolm_backup.v1` and the version but no cross-signing
    /// secret, whose copies under that key are gone after a reset or a recovery-key change. The server here holds no copy
    /// under that key, so the adoption ends `secretsDoNotMatchIdentity` and nothing is written.
    @Test func reencryptingTheBackupKeyAdoptsOnlyTheBackupKey() async throws {
        // Arrange
        let storage = SecretStorageKey.generate()
        let other = SecretStorageKey.generate()
        let open = try await Self.launch(version: try BackupPrivateKey.generate()) { scene, account in
            try await Self.storeSecretStorage(describing: storage, in: account, of: scene, also: other)
            for secret in ["m.cross_signing.master", "m.cross_signing.self_signing", "m.cross_signing.user_signing", "m.megolm_backup.v1"] {
                scene.transport.answer(.get, Self.accountData + secret, status: 404, body: #"{"errcode":"M_NOT_FOUND","error":"no"}"#)
            }
        }
        let gateway = Self.gateway(open)
        let crossSigningReads = open.scene.transport.paths(.get, prefix: Self.accountData + "m.cross_signing.").count
        let backupKeyReads = open.scene.transport.paths(.get, prefix: Self.accountData + "m.megolm_backup.v1").count

        // Act
        let result = await Self.perform(
            on: gateway, in: open,
            .reencryptUnderDefault(defaultKey: .recoveryKey(storage.recoveryKey), otherKey: .recoveryKey(other.recoveryKey), obtaining: .megolmBackupV1),
            consent: nil, responder: LateSheet())
        let crossSigningReadsAfter = open.scene.transport.paths(.get, prefix: Self.accountData + "m.cross_signing.").count
        let backupKeyReadsAfter = open.scene.transport.paths(.get, prefix: Self.accountData + "m.megolm_backup.v1").count
        let writes = Self.secretWrites(open)
        await open.close()

        // Assert
        #expect(result == .identityOperationEnded(.secretsDoNotMatchIdentity))
        #expect(crossSigningReadsAfter == crossSigningReads)
        #expect(backupKeyReadsAfter > backupKeyReads)
        #expect(writes == [])
    }

    /// Resetting the backup whose version holds keys this Mac does not hold (none of its keys is held, so nothing can be
    /// restored first): the reset ends before anything is created, and the gateway answers the server's count of keys at
    /// risk, which Reset Anyway… names (EI 1.27, C73), rather than a bare end.
    @Test func resettingABackupWithKeysAtRiskAnswersTheirCount() async throws {
        // Arrange
        let storage = SecretStorageKey.generate()
        let key = try BackupPrivateKey.generate()
        let open = try await Self.launch(version: key) { scene, account in
            try await Self.storeSecretStorage(describing: storage, in: account, of: scene)
            scene.transport.answer(.get, Self.accountData + "m.secret_storage.default_key", status: 200, body: #"{"key":"k1"}"#)
        }
        let body = #"{"algorithm":"m.megolm_backup.v1.curve25519-aes-sha2","auth_data":{"public_key":"\#(key.publicKey.base64)"},"count":7,"etag":"2","version":"1"}"#
        open.scene.transport.answer(.get, Self.versionPath, status: 200, body: body)
        let gateway = Self.gateway(open)
        let consent = DestructiveConsent(confirming: .keyBackup(open.session.surface.key))

        // Act
        let result = await Self.perform(on: gateway, in: open, .resetBackup(.recoveryKey(storage.recoveryKey)), consent: consent, responder: LateSheet())
        let versionWrites = [HTTPMethod.post, .put, .delete].map { open.scene.transport.paths($0, prefix: Self.versionPath).count }
        let writes = Self.secretWrites(open)
        await open.close()

        // Assert
        #expect(result == .consentRequired(keysAtRisk: 7))
        #expect(versionWrites == [0, 0, 0])
        #expect(writes == [])
    }

    /// Launches the app over one room with `GET /room_keys/version` answering a version opened by `key`, lets `prepare`
    /// script more, and settles the scene, woken by the account's commits, until the owner recorded that version.
    static func launch(version key: BackupPrivateKey, prepare: @escaping (AppScene, RegisteredAccount) async throws -> Void = { _, _ in })
        async throws -> OpenWindow
    {
        let body = #"{"algorithm":"m.megolm_backup.v1.curve25519-aes-sha2","auth_data":{"public_key":"\#(key.publicKey.base64)"},"count":0,"etag":"1","version":"1"}"#
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            scene.transport.answer(.get, versionPath, status: 200, body: body)
            try await prepare(scene, account)
        }
        await open.waitUntilOwned()
        let surface = open.session.surface
        _ = await open.scene.committed(feed: surface.feed) { () -> Bool? in
            let known = try? await surface.readers.read { snapshot throws(StoreFailure) in try BackupStateStore.current(in: snapshot).known != nil }.value
            return known == true ? true : nil
        }
        return open
    }

    /// Performs `action` through `gateway` as a tracked task of `open`'s scene, settling the scene until it returned, so
    /// an action that waits for a request the scene never answers fails at rest; its result.
    static func perform(
        on gateway: SecurityGateway, in open: OpenWindow, _ action: SecurityAction, consent: DestructiveConsent?, responder: any UIAResponder
    ) async -> SecurityResult {
        await open.scene.settled { await gateway.perform(action, consent: consent, responder: responder) }
    }

    /// The security pane's gateway of the shown account, built as `AccountSettings` builds it.
    static func gateway(_ open: OpenWindow) -> SecurityGateway {
        let surface = open.session.surface
        let device = OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.key)
        let operations = OwnerOperations(
            owner: surface.owner, readers: surface.readers, feed: surface.feed,
            context: UIAContext(homeserver: surface.account.homeserver, user: .user(surface.account.userId.rawValue)), opener: RecordedPages())
        return SecurityGateway(
            device: device, owner: surface.owner, readers: surface.readers, operations: operations, commands: surface.commands,
            feed: surface.feed, time: open.scene.time.timeSource, verify: { _ in .stoppedWaiting })
    }

    /// The held backup key's source and the version's trust.
    static func backup(_ open: OpenWindow) async throws -> HeldBackup {
        try await open.session.surface.readers.read { snapshot throws(StoreFailure) in
            var source: KeySource?
            if case .found(let held) = try PrivateKeyStore.key(.backupDecryption, in: snapshot) {
                source = held.source
            }
            return HeldBackup(source: source, trust: try BackupStateStore.current(in: snapshot).trust)
        }.value
    }

    /// The backup preference.
    static func preference(_ open: OpenWindow) async throws -> BackupPreference {
        try await open.session.surface.readers.read { snapshot throws(StoreFailure) in try BackupStateStore.current(in: snapshot).preference }.value
    }

    /// Stores secret storage whose default key `k1` is described by `key` (and a second key `k2` by `also`, when given, with
    /// a copy of `m.megolm_backup.v1` under it, so its description is read), as a sync batch stores account data.
    static func storeSecretStorage(
        describing key: SecretStorageKey, in account: RegisteredAccount, of scene: AppScene, also second: SecretStorageKey? = nil
    ) async throws {
        var documents = [("m.secret_storage.default_key", #"{"key":"k1"}"#)]
        for (id, described) in [("k1", key)] + (second.map { [("k2", $0)] } ?? []) {
            let description = try SecretStorageCrypto.describe(described, derivation: .random)
            documents.append(("m.secret_storage.key.\(id)", String(decoding: JSONValue.object(description).encoded(), as: UTF8.self)))
        }
        if second != nil {
            let entry = #"{"iv":"aaaaaaaaaaaaaaaaaaaaaa==","ciphertext":"YWJj","mac":"bWFjbWFjbWFjbWFjbWFjbWFjbWFjbWFjbWFjbWFjbWE="}"#
            documents.append(("m.megolm_backup.v1", #"{"encrypted":{"k2":\#(entry)}}"#))
        }
        let written = documents
        try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
            for (type, content) in written {
                try txn.execute(GlobalDocumentWrite.insert, Parameters(type, Array(content.utf8)), effect: .changes([.accountData: [.account]]))
            }
        }
    }
}

/// The held backup key's source and the version's trust.
struct HeldBackup: Sendable, Equatable {
    /// Where the held key came from; nil when none is held.
    let source: KeySource?
    /// The version's trust.
    let trust: BackupTrustCode
}

/// One global account-data document, as a sync batch stores it.
private enum GlobalDocumentWrite: StoreStatement {
    /// The insert.
    case insert

    /// The type and the content.
    typealias Bindings = Parameters<String, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO account_data (scope, room_nid, type, content, decode, updated_commit) VALUES (1, -1, ?1, ?2, 1, 1)"
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

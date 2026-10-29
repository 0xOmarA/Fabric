import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// The two trusted sources of a backup key besides secret storage (spec "Server-side key backups": the user entering
/// the key, or secret sharing from a verified own device; EI 1.24, 1.27): a key the user typed opens and trusts the backup
/// and starts its restore (the A50 repair R034), and a key shared before the version was ever read is held until the
/// read judges it instead of being lost (the A49 repair R202).
@Suite(.scratchDirectory)
struct BackupKeySourceTests {
    /// A backup made by another client without secret storage: the user types its decryption key. It is held as entered
    /// by the user, the version becomes `keyMatchesTrustedKey`, and its restore starts; nothing is written to secret
    /// storage.
    @Test func backupKeyEnteredAsRecoveryRestoresAndTrustsTheBackup() async throws {
        // Arrange
        let unit = try await KeyBackupUnit.make()
        let key = try BackupPrivateKey.generate()
        try await unit.read(version: "3", of: key, trust: .untrusted)
        let typed = RecoveryKeyCodec.encode(key.key.secret)
        let own = unit.own

        // Act
        let outcome = try await unit.write { txn throws(StoreFailure) in try EnteredBackupKey.adopt(typed, own: own, in: &txn) }
        let seeded = try await unit.write { txn throws(StoreFailure) in try RestoreProgressStore.isSeeded(try Self.version("3"), in: txn) }

        // Assert
        #expect(outcome == .adopted)
        #expect(try await unit.heldBackupKeySource() == .userEntry)
        #expect(try await unit.state().trust == .keyMatchesTrustedKey)
        #expect(seeded)
    }

    /// A key that opens another version, text that is no key at all, or a key while no version is known is refused, and
    /// nothing is held or restored.
    @Test func wrongBackupKeyIsRefused() async throws {
        // Arrange
        let unit = try await KeyBackupUnit.make()
        let unknown = try await KeyBackupUnit.make()
        try await unit.read(version: "3", of: try BackupPrivateKey.generate(), trust: .untrusted)
        let other = RecoveryKeyCodec.encode(try BackupPrivateKey.generate().key.secret)
        let own = unit.own
        let unknownOwn = unknown.own

        // Act
        let wrong = try await unit.write { txn throws(StoreFailure) in try EnteredBackupKey.adopt(other, own: own, in: &txn) }
        let garbled = try await unit.write { txn throws(StoreFailure) in try EnteredBackupKey.adopt(RecoveryKeyText("EsTc not a key"), own: own, in: &txn) }
        let early = try await unknown.write { txn throws(StoreFailure) in try EnteredBackupKey.adopt(other, own: unknownOwn, in: &txn) }
        let seeded = try await unit.write { txn throws(StoreFailure) in try RestoreProgressStore.isSeeded(try Self.version("3"), in: txn) }

        // Assert
        #expect(wrong == .doesNotOpenVersion)
        #expect(garbled == .notABackupKey)
        #expect(early == .noKnownVersion)
        #expect(try await unit.heldBackupKeySource() == nil)
        #expect(try await unknown.heldBackupKeySource() == nil)
        #expect(try await unit.state().trust == .untrusted)
        #expect(!seeded)
    }

    /// `m.megolm_backup.v1` arrives through secret sharing, answering this device's request, before the acquisition's
    /// version read answered: it is held and the request fulfilled; when the read lands with the version the key opens,
    /// the version is `keyMatchesTrustedKey`.
    @Test func sharedBackupSecretBeforeVersionReadIsNotLost() async throws {
        // Arrange
        let unit = try await KeyBackupUnit.make()
        let key = try BackupPrivateKey.generate()
        let answerer = try DeviceId("OTHERDEV")
        try await unit.write { txn throws(StoreFailure) in try txn.execute(OutstandingBackupRequest.insert, NoBindings(), effect: .bookkeeping) }
        let receipt = SecretReceipt(device: unit.own, creator: IntentCreator(kinds: unit.kinds))
        let content = try Self.secretSend(key)
        let channel = ToDeviceChannel.olm(.device(answerer, curve25519: try Curve25519PrivateKey.generate().publicKey, ed25519: try Ed25519PrivateKey.generate().publicKey))
        let user = unit.own.user
        let kind = ReadBackupVersionKind(device: unit.own, sender: UnreachableServer())
        let answer = try Self.versionAnswer("5", of: key)

        // Act
        let received = try await unit.write { txn throws(StoreFailure) in try receipt.accept(content, from: user, channel: channel, in: &txn) }
        let heldBeforeRead = try await unit.heldBackupKeySource()
        _ = try await unit.write { txn throws(StoreFailure) in try kind.record(.read, answer, ReadBackupVersionPayload(), in: &txn) }
        let answered = try await unit.write { txn throws(StoreFailure) -> Bool in
            guard case .confirmedAbsent = try SecretRequests.outstanding("backupreq", in: txn) else {
                return false
            }
            return true
        }

        // Assert
        #expect(received == .stored(.megolmBackupV1))
        #expect(heldBeforeRead == .secretShare)
        #expect(try await unit.state().trust == .keyMatchesTrustedKey)
        #expect(answered)
    }

    /// Once the version is known, a shared key that does not open it is refused as before: nothing is held and the request
    /// stays open for another device's answer.
    @Test func sharedBackupSecretForAnotherVersionIsRefusedOnceAVersionIsKnown() async throws {
        // Arrange
        let unit = try await KeyBackupUnit.make()
        try await unit.read(version: "5", of: try BackupPrivateKey.generate(), trust: .untrusted)
        try await unit.write { txn throws(StoreFailure) in try txn.execute(OutstandingBackupRequest.insert, NoBindings(), effect: .bookkeeping) }
        let receipt = SecretReceipt(device: unit.own, creator: IntentCreator(kinds: unit.kinds))
        let content = try Self.secretSend(try BackupPrivateKey.generate())
        let channel = ToDeviceChannel.olm(
            .device(try DeviceId("OTHERDEV"), curve25519: try Curve25519PrivateKey.generate().publicKey, ed25519: try Ed25519PrivateKey.generate().publicKey))
        let user = unit.own.user

        // Act
        let received = try await unit.write { txn throws(StoreFailure) in try receipt.accept(content, from: user, channel: channel, in: &txn) }

        // Assert
        #expect(received == .refused(.doesNotMatchPublishedKey))
        #expect(try await unit.heldBackupKeySource() == nil)
    }

    /// `m.secret.send` answering request `backupreq` with `key`.
    static func secretSend(_ key: BackupPrivateKey) throws -> JSONValue {
        SecretSendContent(requestId: "backupreq", secret: String(decoding: ConstantTime.encodeBase64(key.key.secret).revealedForTest, as: UTF8.self))
            .jsonValue()
    }

    /// `GET /room_keys/version` answering version `name`, opened by `key`.
    static func versionAnswer(_ name: String, of key: BackupPrivateKey) throws -> BackupVersionAnswer {
        let body = #"{"algorithm":"m.megolm_backup.v1.curve25519-aes-sha2","auth_data":{"public_key":"\#(key.publicKey.base64)"},"count":0,"etag":"e","version":"\#(name)"}"#
        return .version(try GetRoomKeysVersionCurrentResponse(json: try JSONDocument.parse(Array(body.utf8)).root))
    }

    /// Backup version `name`.
    static func version(_ name: String) throws(StoreFailure) -> BackupVersion {
        do {
            return try BackupVersion(name)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "version"))
        }
    }
}

/// The outstanding request this device sent to `OTHERDEV` for `m.megolm_backup.v1` (state 2, sent).
private enum OutstandingBackupRequest: StoreStatement {
    /// The insert.
    case insert

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO secret_request (secret_name, request_id, state, targets, intent_id)
        VALUES ('m.megolm_backup.v1', 'backupreq', 2, CAST('["OTHERDEV"]' AS BLOB), NULL)
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

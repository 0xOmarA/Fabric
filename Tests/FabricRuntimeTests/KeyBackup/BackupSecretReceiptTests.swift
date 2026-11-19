import FabricAPI
import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

@Suite(.scratchDirectory)
struct BackupSecretReceiptTests {
    @Test func oldVersionReadsStillDecode() throws {
        // Arrange
        let original = try JSONDocument.parse(Array("{}".utf8))

        // Act
        let payload = try ReadBackupVersionPayload(json: original.root)

        // Assert
        #expect(payload.reply == nil)
        #expect(ReadBackupVersionKind.payloadVersions.oldestReadable == 1)
        #expect(ReadBackupVersionKind.payloadVersions.current == 2)
    }

    @Test func anAskedDeviceWithoutACrossSignatureCannotProvideTheKey() async throws {
        // Arrange
        let fixture = try await BackupSecretReceiptFixture.make(signed: false)

        // Act
        let outcome = try await fixture.receive(fixture.key)

        // Assert
        #expect(outcome == .refused(.untrustedChannel))
        #expect(try await fixture.core.intents(of: ReadBackupVersionKind.id) == 0)
        #expect(try await fixture.heldKeySource() == nil)
    }

    @Test func aTrustedReplyWithAnotherBackupsKeyIsRefused() async throws {
        // Arrange
        let fixture = try await BackupSecretReceiptFixture.make(signed: true)

        // Act
        let outcome = try await fixture.receive(BackupPrivateKey.generate())

        // Assert
        #expect(outcome == .refused(.doesNotMatchPublishedKey))
        #expect(try await fixture.core.intents(of: ReadBackupVersionKind.id) == 1)
        #expect(try await fixture.heldKeySource() == nil)
    }

    @Test func aTrustedReplyOverPlaintextIsRefused() async throws {
        // Arrange
        let fixture = try await BackupSecretReceiptFixture.make(signed: true)

        // Act
        let outcome = try await fixture.receive(fixture.key, channel: .plaintext)

        // Assert
        #expect(outcome == .refused(.untrustedChannel))
        #expect(try await fixture.heldKeySource() == nil)
    }

    @Test func aReplyAfterTheVersionChangedIsRefusedEvenIfThePublicKeyIsTheSame() async throws {
        // Arrange
        let fixture = try await BackupSecretReceiptFixture.make(signed: true)
        try await fixture.record(version: "2")

        // Act
        let outcome = try await fixture.receive(fixture.key)

        // Assert
        #expect(outcome == .refused(.untrustedChannel))
        #expect(try await fixture.core.intents(of: ReadBackupVersionKind.id) == 0)
        #expect(try await fixture.heldKeySource() == nil)
    }

    @Test func aFreshReadRefusesAReplyWhenSyncHasYetToShowTheReplacementVersion() async throws {
        // Arrange
        let fixture = try await BackupSecretReceiptFixture.make(signed: true)

        // Act
        let outcome = try await fixture.receive(fixture.key)
        #expect(outcome == .checkingBackupVersion)
        #expect(try await fixture.heldKeySource() == nil)
        let payload = try await fixture.pendingCheck()

        try await fixture.record(version: "2", for: payload)

        // Assert
        #expect(try await fixture.heldKeySource() == nil)
    }

    @Test func aFreshReadAcceptsTheKeyForTheSameVersion() async throws {
        // Arrange
        let fixture = try await BackupSecretReceiptFixture.make(signed: true)

        // Act
        let outcome = try await fixture.receive(fixture.key)
        #expect(outcome == .checkingBackupVersion)
        #expect(try await fixture.heldKeySource() == nil)

        try await fixture.record(version: "1", for: fixture.pendingCheck())

        // Assert
        #expect(try await fixture.heldKeySource() == .secretShare)
    }
}

/// A verified Mac, an addressed stand-in device and a real recorded request for version 1.
private struct BackupSecretReceiptFixture {
    let core: CoreUnitStore
    let creator: IntentCreator
    let key: BackupPrivateKey
    let requestID: String
    let channel: ToDeviceChannel

    static func make(signed: Bool) async throws -> Self {
        let core = try await CoreUnitStore.make()
        let own = core.own
        let kind = ReadBackupVersionKind(device: own, sender: UnreachableServer())
        var kinds = core.kinds
        try kinds.register(kind)
        let creator = IntentCreator(kinds: kinds)
        let identity = try UnitCrossSigning.create(for: own.user)
        let ownKeys = try identity.deviceKeys(own.device, secrets: OlmAccountSecrets.generate(), crossSigned: true)
        let target = try DeviceId("STANDIN")
        let targetSecrets = try OlmAccountSecrets.generate()
        let targetKeys = try identity.deviceKeys(target, secrets: targetSecrets, crossSigned: signed)
        let key = try BackupPrivateKey.generate()
        let answer = try versionAnswer("1", of: key)
        let requestID = try await core.write { txn throws(StoreFailure) -> String? in
            try identity.install([ownKeys, targetKeys], in: &txn)
            try identity.markVerifiedHere(in: &txn)
            _ = try kind.record(.read, answer, ReadBackupVersionPayload(), in: &txn)
            guard let backup = try BackupSecretRequest.needed(by: own, in: txn) else {
                return nil
            }
            let id = backup.nextID()
            // Plant a request even for an unverified target to isolate the receive-time trust rule.
            try SecretRequests(device: own, creator: creator).request(.megolmBackupV1, id: id, from: target, dependencies: [], in: &txn)
            return id
        }
        return Self(
            core: core, creator: creator, key: key, requestID: try #require(requestID),
            channel: .olm(.device(target, curve25519: targetSecrets.identityKey.publicKey, ed25519: targetSecrets.signingKey.publicKey)))
    }

    func receive(_ supplied: BackupPrivateKey, channel override: ToDeviceChannel? = nil) async throws -> SecretReceiptOutcome {
        let receipt = SecretReceipt(device: core.own, creator: creator)
        let secret = supplied.key.secret.withSecretBytes { Base64.encode($0) }
        let content = SecretSendContent(requestId: requestID, secret: secret).jsonValue()
        let sender = core.own.user
        let delivery = override ?? channel
        return try await core.write { txn throws(StoreFailure) in try receipt.accept(content, from: sender, channel: delivery, in: &txn) }
    }

    func pendingCheck() async throws -> ReadBackupVersionPayload {
        let id = IdempotencyKey(kind: ReadBackupVersionKind.id, naturalText: requestID)
        let pending = try await core.read { txn throws(StoreFailure) -> ReadBackupVersionPayload? in
            guard let holder = try IntentRecords.liveHolder(of: id, in: txn),
                case .found(let payload) = try IntentRecords.payload(of: holder, as: ReadBackupVersionKind.self, in: txn)
            else {
                return nil
            }
            return payload
        }
        return try #require(pending)
    }

    func record(version: String, for payload: ReadBackupVersionPayload = ReadBackupVersionPayload()) async throws {
        let kind = ReadBackupVersionKind(device: core.own, sender: UnreachableServer())
        let answer = try Self.versionAnswer(version, of: key)
        _ = try await core.write { txn throws(StoreFailure) in try kind.record(.read, answer, payload, in: &txn) }
    }

    func heldKeySource() async throws -> KeySource? {
        try await core.read { txn throws(StoreFailure) in
            guard case .found(let held) = try PrivateKeyStore.key(.backupDecryption, in: txn) else { return nil }
            return held.source
        }
    }

    private static func versionAnswer(_ name: String, of key: BackupPrivateKey) throws -> BackupVersionAnswer {
        let body: JSONValue = [
            "algorithm": "m.megolm_backup.v1.curve25519-aes-sha2", "version": .string(name), "etag": "e",
            "count": 0, "auth_data": ["public_key": .string(key.publicKey.base64)],
        ]
        return .version(try GetRoomKeysVersionCurrentResponse(json: JSONDocument.parse(body.encoded()).root))
    }
}

import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// A backed-up session whose creating device this Mac does not know is kept for its first message, whatever the order
/// in which the backup and the message arrive (the owner's report of 2026-11-13: one restore in three left a message
/// unreadable after the right recovery key). A backup copy names the device that created its session, never the
/// device's owner; the restore used to store a copy only when a message was already waiting for its session, and
/// dropped it otherwise. The losing order is made on purpose here: the backup's copy is applied (through the same import
/// the full restore and the on-demand fetch use) before its message exists, and only then does the message arrive.
@Suite(.serialized, .scratchDirectory)
struct HeldBackupCopyTests {
    /// The backup's copy of bob's session, from a device this Mac never listed, is applied before any message of the
    /// session is stored; bob's message then arrives and decrypts with the backup's copy. A message of the same session
    /// sent as mallory afterwards is refused: the session's owner was bound to its first message's sender.
    @Test func aKeyRestoredBeforeItsMessageArrivesDecryptsThatMessage() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let backup = try await UnitBackup.make(on: unit)
        let bob = try UnitCreator.of(try UserId("@bob:fabric.test"))
        var session = try Megolm.newOutbound()
        let copy = try UnitBackup.copy(of: session, createdBy: bob, for: backup.key.publicKey)
        let id = try MegolmSessionIdText.of(session)

        // Act
        try await backup.applyFetched(copy, session: id, room: unit.room, on: unit)
        let first = try await unit.events(["$from-bob"], from: bob.user, session: &session)
        _ = try await unit.decrypt(first)
        let forged = try await unit.events(["$as-mallory"], from: try UserId("@mallory:fabric.test"), session: &session)
        _ = try await unit.decrypt(forged)

        // Assert
        guard case .decrypted = try await unit.read(first[0]) else {
            Issue.record("bob's message stayed undecryptable: \(String(describing: try await unit.reason(of: first[0])))")
            return
        }
        #expect(try await unit.reason(of: forged[0]) == .invalid(.senderMismatch))
    }

    /// A copy whose claimed signing key is not an Ed25519 key is refused with that reason: bob's waiting message says the
    /// backup's copy is unusable, as `backupCopyUnusable(invalidClaimedKey)`. Read as naming no key (as it was), the copy
    /// was counted with the copies naming none and the message's reason never said why.
    @Test func aCopyClaimingAnInvalidSigningKeyIsRefusedWithItsReason() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let backup = try await UnitBackup.make(on: unit)
        let bob = try UnitCreator.of(try UserId("@bob:fabric.test"))
        var session = try Megolm.newOutbound()
        let copy = try UnitBackup.copy(of: session, createdBy: bob, for: backup.key.publicKey, claiming: try UnitBackup.invalidEd25519())
        let id = try MegolmSessionIdText.of(session)
        let first = try await unit.events(["$from-bob"], from: bob.user, session: &session)
        _ = try await unit.decrypt(first)

        // Act
        try await backup.applyFetched(copy, session: id, room: unit.room, on: unit)

        // Assert
        #expect(try await unit.reason(of: first[0]) == .backupCopyUnusable(.invalidClaimedKey))
    }

    /// What bounds the held copies: one is read only while its version is current, so when the store records a new
    /// current version the copies held from the old one are dropped. A copy of version 1 is held; the store then reads
    /// version 2 as current, and no copy is held any more.
    @Test func aNewBackupVersionDropsTheCopiesHeldFromTheOldOne() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let backup = try await UnitBackup.make(on: unit)
        let bob = try UnitCreator.of(try UserId("@bob:fabric.test"))
        let session = try Megolm.newOutbound()
        let copy = try UnitBackup.copy(of: session, createdBy: bob, for: backup.key.publicKey)
        try await backup.applyFetched(copy, session: try MegolmSessionIdText.of(session), room: unit.room, on: unit)
        let heldBefore = try await unit.read { snapshot throws(StoreFailure) in try snapshot.query(HeldCopyRows.count, NoBindings()).first ?? 0 }
        let next = try KnownBackupVersion(
            version: try BackupVersion("2"),
            rawAuthData: JSONValue.object(JSONObject(members: [JSONObject.Member(key: "public_key", value: .string(try BackupPrivateKey.generate().publicKey.base64))])).encoded())

        // Act
        _ = try await unit.write { txn throws(StoreFailure) in try BackupStateStore.recordRead(.known(next), trust: .signedByMaster, in: &txn) }
        let heldAfter = try await unit.read { snapshot throws(StoreFailure) in try snapshot.query(HeldCopyRows.count, NoBindings()).first ?? 0 }

        // Assert
        #expect(heldBefore == 1)
        #expect(heldAfter == 0)
    }

    /// The order the restore always handled: the message is stored first (undecryptable, waiting), then the backup's copy
    /// arrives and decrypts it. Kept beside the losing order so both orders are read the same way.
    @Test func aKeyRestoredAfterItsMessageArrivedDecryptsThatMessage() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let backup = try await UnitBackup.make(on: unit)
        let bob = try UnitCreator.of(try UserId("@bob:fabric.test"))
        var session = try Megolm.newOutbound()
        let copy = try UnitBackup.copy(of: session, createdBy: bob, for: backup.key.publicKey)
        let id = try MegolmSessionIdText.of(session)
        let first = try await unit.events(["$from-bob"], from: bob.user, session: &session)
        _ = try await unit.decrypt(first)
        let waited = try await unit.reason(of: first[0])

        // Act
        try await backup.applyFetched(copy, session: id, room: unit.room, on: unit)

        // Assert
        #expect(waited != nil)
        guard case .decrypted = try await unit.read(first[0]) else {
            Issue.record("bob's message stayed undecryptable: \(String(describing: try await unit.reason(of: first[0])))")
            return
        }
    }
}

/// A key backup on a unit store: a known version whose public key is `key`'s, backing up enabled, and the key held as the
/// recovery key would leave it.
struct UnitBackup {
    /// The backup's private key.
    let key: BackupPrivateKey
    /// The version.
    let version: BackupVersion

    /// Makes the backup current on `unit` and holds its key.
    static func make(on unit: DecryptionUnit) async throws -> UnitBackup {
        let key = try BackupPrivateKey.generate()
        let version = try BackupVersion("1")
        let known = try KnownBackupVersion(
            version: version,
            rawAuthData: JSONValue.object(JSONObject(members: [JSONObject.Member(key: "public_key", value: .string(key.publicKey.base64))])).encoded())
        let own = unit.unit.own
        let adopted = try await unit.write { txn throws(StoreFailure) in
            try BackupStateStore.recordRead(.known(known), trust: .signedByMaster, in: &txn)
            try BackupStateStore.setPreference(.enabled, in: &txn)
            return try BackupKeys.adopt(key, source: .userEntry, own: own, in: &txn)
        }
        guard case .adopted = adopted else {
            throw UnitBackupFailure.keyNotAdopted
        }
        return UnitBackup(key: key, version: version)
    }

    /// The backup's copy of `session` (exported at its first index), created by `creator`, encrypted to `publicKey` as
    /// another client uploads it.
    static func copy(
        of session: MegolmOutboundState, createdBy creator: UnitCreator, for publicKey: Curve25519PublicKey, claiming claimed: String? = nil
    ) throws -> KeyBackupData {
        let exported = try Megolm.export(Megolm.inbound(fromOutbound: session), at: MessageIndex(0))
        let keyText = exported.base64.withSecretBytes { String(decoding: $0, as: UTF8.self) }
        let plaintext: JSONValue = [
            "algorithm": "m.megolm.v1.aes-sha2", "sender_key": .string(creator.curve.base64), "session_key": .string(keyText),
            "sender_claimed_keys": ["ed25519": .string(claimed ?? creator.ed25519.base64)], "forwarding_curve25519_key_chain": [],
        ]
        let sealed = try BackupCipher.encrypt(SecretBytes(plaintext.encoded()), for: publicKey)
        let data = BackedUpSessionData(ciphertext: sealed.ciphertextBase64, ephemeral: sealed.ephemeralBase64, mac: sealed.macBase64)
        guard case .object(let sessionData) = data.jsonValue() else {
            throw UnitBackupFailure.notAnObject
        }
        return KeyBackupData(firstMessageIndex: 0, forwardedCount: 0, isVerified: false, sessionData: sessionData)
    }

    /// The Base64 of 32 bytes that are not an Ed25519 public key (the first such pattern of a fixed sequence).
    static func invalidEd25519() throws -> String {
        for first in UInt8.min...UInt8.max {
            let text = Base64.encode([first] + [UInt8](repeating: 0xFF, count: 31))
            if (try? Ed25519PublicKey(base64: text)) == nil {
                return text
            }
        }
        throw UnitBackupFailure.noInvalidKey
    }

    /// Applies `data`, the backup's answer for `session` of `room`, as the on-demand fetch settles it: through the import
    /// the full restore uses too.
    func applyFetched(_ data: KeyBackupData, session: FabricCore.MegolmSessionId, room: RoomId, on unit: DecryptionUnit) async throws {
        let kind = BackupFetchKind(device: unit.unit.own, sender: UnreachableServer(), decryption: unit.decryption, creator: unit.creator)
        let payload = BackupFetchPayload(session: session, room: room, version: version, stage: .answered(.copy(data)))
        _ = try await unit.write { txn throws(StoreFailure) in try kind.runLocal(.settle, payload, in: &txn) }
    }
}

/// Why a unit backup could not be made.
enum UnitBackupFailure: Error {
    /// The key did not open the version it was made for.
    case keyNotAdopted
    /// The session data did not encode as an object.
    case notAnObject
    /// No pattern of the sequence failed to decode as an Ed25519 key.
    case noInvalidKey
}

/// Counts the backup's held copies.
private enum HeldCopyRows: StoreQuery {
    /// All of them.
    case count

    /// None.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM backup_held_copy" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

import FabricAPI
import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// A backup version whose `auth_data` lacks `public_key` (EI 1.27; the audit's Y-1): the API layer accepts such an answer
/// and `BackupAuthData` does not, so only an off-spec server sends it. Fabric records it as a version it cannot use, with
/// its version text, never as "the server has no backup": the copies held from the backup stay, and the configuration
/// reads the server as having a backup Fabric cannot trust. Before, the read recorded no backup and dropped every held
/// copy. A verification then asks for no backup key, which nothing could check.
@Suite(.serialized, .scratchDirectory)
struct UnusableBackupVersionTests {
    /// A known version 1 with one held copy; the version read then answers version 2 without `public_key`: the store
    /// holds version 2 as unusable, uploads paused (`notApplicable`), the generation advanced, the copy still held, and the
    /// configuration's reading names version 2 as unusable.
    @Test func aVersionWithoutAPublicKeyIsKeptAsUnusableAndKeepsTheHeldCopies() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let backup = try await UnitBackup.make(on: unit)
        let bob = try UnitCreator.of(try UserId("@bob:fabric.test"))
        let session = try Megolm.newOutbound()
        let copy = try UnitBackup.copy(of: session, createdBy: bob, for: backup.key.publicKey)
        try await backup.applyFetched(copy, session: try MegolmSessionIdText.of(session), room: unit.room, on: unit)
        let before = try await unit.read { snapshot throws(StoreFailure) in try BackupStateStore.current(in: snapshot) }
        let kind = ReadBackupVersionKind(device: unit.unit.own, sender: UnreachableServer())
        let answer = try Self.answer(version: "2", authData: JSONObject(members: [JSONObject.Member(key: "signatures", value: [:])]))
        let two = try BackupVersion("2")
        let twoID = try BackupVersionID("2")

        // Act
        _ = try await unit.write { txn throws(StoreFailure) in try kind.record(.read, .version(answer), ReadBackupVersionPayload(), in: &txn) }
        let after = try await unit.read { snapshot throws(StoreFailure) in try BackupStateStore.current(in: snapshot) }
        let reading = try await unit.read { snapshot throws(StoreFailure) in try BackupVersionReading.current(in: snapshot) }
        let held = try await unit.read { snapshot throws(StoreFailure) in try snapshot.query(UnusableHeldCopyRows.count, NoBindings()).first ?? 0 }
        let own = unit.unit.own
        let asked = try await unit.write { txn throws(StoreFailure) in try FlowContextBuilder.standing(of: own, in: txn).backup }

        // Assert
        #expect(after.version == .unusable(two))
        #expect(after.trust == .notApplicable)
        #expect(after.generation.value == before.generation.value + 1)
        #expect(after.preference == .enabled)
        #expect(held == 1)
        #expect(reading == .unusable(twoID))
        #expect(asked == .noVersion)
    }

    /// The same unusable version read again changes nothing (same version, no new generation); once the server's
    /// `auth_data` for it carries a public key, the version is known, with its key's trust evaluated, still in the same
    /// generation, as nothing was ever uploaded to it.
    @Test func theUnusableVersionReadAgainAndThenReadableStaysInItsGeneration() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        _ = try await UnitBackup.make(on: unit)
        let kind = ReadBackupVersionKind(device: unit.unit.own, sender: UnreachableServer())
        let unusable = try Self.answer(version: "2", authData: JSONObject())
        let fixedKey = try BackupPrivateKey.generate().publicKey.base64
        let readable = try Self.answer(version: "2", authData: JSONObject(members: [JSONObject.Member(key: "public_key", value: .string(fixedKey))]))
        let two = try BackupVersion("2")
        _ = try await unit.write { txn throws(StoreFailure) in try kind.record(.read, .version(unusable), ReadBackupVersionPayload(), in: &txn) }
        let first = try await unit.read { snapshot throws(StoreFailure) in try BackupStateStore.current(in: snapshot) }

        // Act
        _ = try await unit.write { txn throws(StoreFailure) in try kind.record(.read, .version(unusable), ReadBackupVersionPayload(), in: &txn) }
        let again = try await unit.read { snapshot throws(StoreFailure) in try BackupStateStore.current(in: snapshot) }
        _ = try await unit.write { txn throws(StoreFailure) in try kind.record(.read, .version(readable), ReadBackupVersionPayload(), in: &txn) }
        let fixed = try await unit.read { snapshot throws(StoreFailure) in try BackupStateStore.current(in: snapshot) }

        // Assert
        #expect(again == first)
        #expect(fixed.known?.version == two)
        #expect(fixed.known?.authData.publicKey == fixedKey)
        #expect(fixed.generation == first.generation)
    }

    /// The `GET /room_keys/version` answer naming `version` with `authData`, of the one algorithm Fabric backs up with.
    static func answer(version: String, authData: JSONObject) throws -> GetRoomKeysVersionCurrentResponse {
        GetRoomKeysVersionCurrentResponse(
            algorithm: .mMegolmBackupV1Curve25519AesSha2, authData: authData,
            count: 0, etag: "0", version: try BackupVersionID(version))
    }
}

/// Counts the backup's held copies.
private enum UnusableHeldCopyRows: StoreQuery {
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

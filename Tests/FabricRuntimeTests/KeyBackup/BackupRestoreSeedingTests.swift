import FabricCore
import FabricCrypto
import FabricE2EE
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// The full restore's seeding (EI 1.27 "Full restore"): `restore_progress` gets a row for every room the store knows,
/// and a version counts as seeded once it has a row. A store that knows no room has nothing to seed, so the job plans
/// nothing until the store learns of a room: a seed that wrote no row left the version unseeded, and the job loop
/// seeded again on every pass without end, so an account without rooms that held the backup key of its version never
/// went quiet (run-17 S-PORT-REST: a process host never settled after enabling the backup of a fresh account).
@Suite(.scratchDirectory)
struct BackupRestoreSeedingTests {
    /// A known version whose key this device holds, on a store that knows no room: the restore is drained, and stays
    /// drained after a seed written anyway (which writes no row); once the store knows a room the plan is that version's
    /// seed, and after the seed the plan is that room.
    @Test func restoreOfAStoreWithoutRoomsPlansNothingUntilARoomIsKnown() async throws {
        // Arrange
        let unit = try await SeedingUnit.make()
        let key = try BackupPrivateKey.generate()
        try await unit.backup.hold(key, source: .userEntry)
        try await unit.backup.read(version: "7", of: key, trust: .keyMatchesTrustedKey)
        let version = try BackupVersion("7")

        // Act
        let withoutRooms = try await unit.plan()
        try await unit.backup.write { txn throws(StoreFailure) in try RestoreProgressStore.seed(version, in: &txn) }
        let afterAnEmptySeed = try await unit.plan()
        try await unit.backup.write { txn throws(StoreFailure) in _ = try txn.intern(try SeedingUnit.room()) }
        let withARoom = try await unit.plan()
        try await unit.backup.write { txn throws(StoreFailure) in try RestoreProgressStore.seed(version, in: &txn) }
        let afterTheSeed = try await unit.plan()

        // Assert
        #expect(withoutRooms == .drained)
        #expect(afterAnEmptySeed == .drained)
        #expect(withARoom == .seed("7"))
        #expect(afterTheSeed == .room)
    }
}

/// The restore job over a key-backup unit's store that knows no room (`KeyBackupUnit.make()` makes one known).
private struct SeedingUnit {
    /// The store and its backup state.
    let backup: KeyBackupUnit
    /// The job.
    let job: BackupRestoreJob

    /// A fresh store that knows no room, and the restore job over it.
    static func make() async throws -> SeedingUnit {
        let bound = try await CryptoStore.bound()
        let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("FIXTUREDEV"), account: bound.fixture.store.account)
        var kinds = IntentKindRegistry()
        try kinds.register(ReadBackupVersionKind(device: own, sender: UnreachableServer()))
        let backup = KeyBackupUnit(bound: bound, own: own, kinds: kinds)
        let creator = IntentCreator(kinds: backup.kinds)
        let job = BackupRestoreJob(
            device: backup.own, sender: UnreachableServer(), decryption: DecryptionService(device: backup.own, creator: creator, sources: .detached),
            creator: creator)
        return SeedingUnit(backup: backup, job: job)
    }

    /// The room the test makes known.
    static func room() throws(StoreFailure) -> RoomId {
        do {
            return try RoomId("!seeded:fabric.test")
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "room id"))
        }
    }

    /// The job's next plan, as a reading.
    func plan() async throws -> RestorePlanReading {
        let job = job
        return try await backup.bound.fixture.readers().read { snapshot throws(StoreFailure) -> RestorePlanReading in
            switch try job.prepareChunk(snapshot) {
            case .drained: .drained
            case .chunk(.seed(let version)): .seed(version.rawValue)
            case .chunk(.room): .room
            case .chunk(.reclassify): .reclassify
            }
        }.value
    }
}

/// What the restore job plans next.
private enum RestorePlanReading: Sendable, Equatable {
    /// Nothing.
    case drained
    /// The seed of this version.
    case seed(String)
    /// A room's restore.
    case room
    /// A follow-up classifying waiting events again.
    case reclassify
}

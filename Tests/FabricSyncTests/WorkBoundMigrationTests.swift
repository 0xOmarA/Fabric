import FabricCore
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The `work` module's steps from version 3 to 4 (`intent_bound`, DESIGN 3.12.3) and from 4 to 5 (the bound's wait on the
/// machine's continuous clock, `IntentBoundMark`), and builds that know only version 3 or 4 meeting a store this build
/// took further.
@Suite(.serialized, .scratchDirectory)
struct WorkBoundMigrationTests {
    /// The checked-in version 3 fixture, migrated by its owner: the module records this build's version, the bounds' table
    /// exists and is empty, and the fixture's intent is kept as it was. An intent from before the step has no bound row, so the
    /// engine starts its hour the first time it looks at it (`IntentEngine.boundAdmits`).
    @Test func versionThreeGainsAnEmptyBoundsTable() async throws {
        // Arrange
        let target = try Self.copy(of: .third)
        let intentsBefore = try RawStore.integer("SELECT count(*) FROM intent", on: target.store)

        // Act
        let writer = try await target.writer()
        _ = try await target.migrator().runPendingSteps(writer: writer, context: SchemaFixture.context, trace: TraceID.random())
        await writer.release()
        let version = try RawStore.integer("SELECT version FROM schema_module WHERE module = 'work'", on: target.store)
        let bounds = try RawStore.integer("SELECT count(*) FROM intent_bound", on: target.store)
        let intentsAfter = try RawStore.integer("SELECT count(*) FROM intent", on: target.store)

        // Assert
        #expect(version == WorkModule.currentVersion.value)
        #expect(version == 5)
        #expect(bounds == 0)
        #expect(intentsAfter == intentsBefore)
    }

    /// A build whose `work` module knows version 3 meets the version 4 fixture: its owner refuses the store
    /// (`schemaTooNew(4)`), its readers open it read-only at version 4, and the file keeps its exact bytes, so no older
    /// build sends a held message by itself.
    @Test func aBuildThatKnowsVersionThreeRefusesTheStoreAndLeavesItUnchanged() async throws {
        // Arrange
        let target = try Self.copy(of: .fourth)
        let older = try SchemaModuleSet.accountStore(
            AccountSchema.dataCoreModules.filter { $0.id != WorkModule.id } + [VersionThreeWorkModule.self])
        let before = try FileBytes.digest(target.store.paths.store)

        // Act
        let acquisition: OwnershipFailure?
        do {
            _ = try await FileLeaseAcquirer(modules: older).acquire(target.store, as: .app, wait: .immediate)
            acquisition = nil
        } catch {
            acquisition = error
        }
        let outcome = try StoreOpening.openReaders(target.store, modules: older, connections: try ReaderCount(1), profile: .host, sealing: target.keys)
        let after = try FileBytes.digest(target.store.paths.store)

        // Assert
        #expect(acquisition == .schemaTooNew(.fourth))
        #expect(OpenedStore.summary(outcome) == .readOnly(4))
        #expect(after == before)
    }

    /// The checked-in version 4 fixture, migrated by its owner: the module records version 5, and the fixture's bound row
    /// keeps its act's instant with no wait, boot, continuous reading or wall reading, which the engine's first look gives
    /// it once (`IntentBoundMark.waited(at:bound:)`, never more than five minutes short of the bound).
    @Test func versionFourKeepsItsBoundRowWithNoWait() async throws {
        // Arrange
        let target = try Self.copy(of: .fourth)

        // Act
        let writer = try await target.writer()
        _ = try await target.migrator().runPendingSteps(writer: writer, context: SchemaFixture.context, trace: TraceID.random())
        await writer.release()
        let version = try RawStore.integer("SELECT version FROM schema_module WHERE module = 'work'", on: target.store)
        let since = try RawStore.integer("SELECT since_ms FROM intent_bound", on: target.store)
        let unset = try RawStore.integer(
            "SELECT count(*) FROM intent_bound WHERE waited_ms IS NULL AND boot IS NULL AND mono_ms IS NULL AND read_ms IS NULL", on: target.store)

        // Assert
        #expect(version == 5)
        #expect(since == 1_794_700_800_000)
        #expect(unset == 1)
    }

    /// A build whose `work` module knows version 4 meets the version 5 fixture: its owner refuses the store
    /// (`schemaTooNew(5)`), its readers open it read-only at version 5, and the file keeps its exact bytes, so no build
    /// that judges the bound on two clocks writes into it.
    @Test func aBuildThatKnowsVersionFourRefusesTheStoreAndLeavesItUnchanged() async throws {
        // Arrange
        let target = try Self.copy(of: .fifth)
        let older = try SchemaModuleSet.accountStore(
            AccountSchema.dataCoreModules.filter { $0.id != WorkModule.id } + [VersionFourWorkModule.self])
        let before = try FileBytes.digest(target.store.paths.store)

        // Act
        let acquisition: OwnershipFailure?
        do {
            _ = try await FileLeaseAcquirer(modules: older).acquire(target.store, as: .app, wait: .immediate)
            acquisition = nil
        } catch {
            acquisition = error
        }
        let outcome = try StoreOpening.openReaders(target.store, modules: older, connections: try ReaderCount(1), profile: .host, sealing: target.keys)
        let after = try FileBytes.digest(target.store.paths.store)

        // Assert
        #expect(acquisition == .schemaTooNew(.fifth))
        #expect(OpenedStore.summary(outcome) == .readOnly(5))
        #expect(after == before)
    }

    /// A copy of the `work` fixture at `version` in a fresh root.
    private static func copy(of version: SchemaVersion) throws -> SchemaFixture {
        let target = try SchemaFixture(
            rootURL: try TestScratch.newFolder(named: "sync"), modules: try AccountSchema.dataCoreModuleSet(), creation: .useExisting)
        try FileManager.default.createDirectory(at: target.store.paths.spill, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: FixtureContent.url(WorkModule.id, version), to: target.store.paths.store)
        return target
    }
}

/// The `work` module as a build before the bound declared it: version 3, with the steps to 3.
private enum VersionThreeWorkModule: SchemaModule {
    /// `work`.
    static let id = WorkModule.id
    /// Version 3.
    static let currentVersion = SchemaVersion.third
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// Never run here: the store exists.
    static let creation = WorkModule.creation
    /// The steps to version 3.
    static let steps = Array(WorkModule.steps.prefix(2))
    /// As the module requires.
    static let requires = WorkModule.requires
}

/// The `work` module as the build before the bound's continuous clock declared it: version 4, with the steps to 4.
private enum VersionFourWorkModule: SchemaModule {
    /// `work`.
    static let id = WorkModule.id
    /// Version 4.
    static let currentVersion = SchemaVersion.fourth
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// Never run here: the store exists.
    static let creation = WorkModule.creation
    /// The steps to version 4.
    static let steps = Array(WorkModule.steps.prefix(3))
    /// As the module requires.
    static let requires = WorkModule.requires
}

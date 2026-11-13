import FabricCore
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Schema modules under ownership and across builds (backbone 3.8; DC 2.6; attacks R1-IC-09, C7, C12).
@Suite(.scratchDirectory)
struct SchemaEvolutionTests {
    /// The successor of the largest representable schema version is a typed refusal, never a trap, while an
    /// ordinary version steps to the next number.
    @Test func largestSchemaVersionHasNoSuccessorAndOrdinaryVersionsStepByOne() throws {
        // Arrange
        let largest = try SchemaVersion(Int64.max)
        let ordinary = try SchemaVersion(41)

        // Act
        let refusal = #expect(throws: SchemaVersionError.self) { try largest.next() }
        let successor = try ordinary.next()

        // Assert
        #expect(refusal == .exhausted(Int64.max))
        #expect(successor.value == 42)
    }

    /// R1-IC-09: a non-fenced database whose module a newer build moved to version 2 with its writer floor
    /// raised to build 9 is readable by build 4 but never written by it; the refusal is typed and the file
    /// keeps its bytes.
    @Test func olderWriterRefusesAdditiveDatabase() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "store")
        let url = root.appending(path: "registry.sqlite")
        try await Self.seedRegistry(url)
        let before = try FileBytes.databaseDigests(url)
        let older = try await SharedDatabase.open(
            url, kind: .registry, modules: try SchemaModuleSet([NoteModule.self]), profile: .agent, build: Builds.older
        ).database

        // Act
        let failure = await #expect(throws: StoreFailure.self) {
            try await older.write { txn throws(StoreFailure) in try txn.execute(NoteInsert.body, "from the old build") }
        }
        let bodies = try await older.read { txn throws(StoreFailure) in try txn.query(NoteBodies.all, NoBindings()) }

        // Assert
        #expect(older.access == .readOnly(ProbeVersions.two))
        #expect(failure == .schemaTooNew(ProbeVersions.two))
        #expect(bodies == ["from the new build"])
        #expect(try FileBytes.databaseDigests(url) == before)
    }

    /// An additive file whose module a newer build extended with a column, without raising `min_writer_build`, stays
    /// writable by an older build, and the newer build reads both builds' rows (backbone 3.8).
    @Test func olderBuildKeepsWritingAnAdditiveDatabaseWhoseFloorIsNotRaised() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "store")
        let url = root.appending(path: "agent.sqlite")
        let newer = try await SharedDatabase.open(
            url, kind: .agentStatus, modules: try SchemaModuleSet([NoteModuleAddedColumn.self]), profile: .agent,
            build: Builds.newer
        ).database
        try await newer.write { txn throws(StoreFailure) in try txn.execute(NoteInsert.body, "new") }
        let older = try await SharedDatabase.open(
            url, kind: .agentStatus, modules: try SchemaModuleSet([NoteModule.self]), profile: .agent, build: Builds.older
        ).database

        // Act
        try await older.write { txn throws(StoreFailure) in try txn.execute(NoteInsert.body, "old") }
        let bodies = try await newer.read { txn throws(StoreFailure) in try txn.query(NoteBodies.all, NoBindings()) }

        // Assert
        #expect(older.access == .writable)
        #expect(bodies == ["new", "old"])
    }

    /// BB-A10 storage part, `schemaTooNew`: an account store a newer build migrated is refused by an older
    /// build with nothing written.
    @Test func storeOfANewerSchemaIsRefusedAndLeftByteIdentical() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "store")
        let newer = try StoreFixture(rootURL: root, modules: [ProbeModuleV2.self])
        let before = try FileBytes.databaseDigests(newer.store.paths.store)
        let older = try StoreFixture(rootURL: root, creation: .useExisting, modules: [ProbeModule.self])

        // Act
        let failure = await #expect(throws: OwnershipFailure.self) {
            _ = try await older.acquirer().acquire(older.store, as: .app, wait: .immediate)
        }

        // Assert
        #expect(failure == .schemaTooNew(ProbeVersions.two))
        #expect(try FileBytes.databaseDigests(older.store.paths.store) == before)
    }

    /// The owner runs a pending migration step exactly once: the first run reports one step, a second run is
    /// `upToDate`, and the column the step added can be queried (backbone 3.8).
    @Test func ownerRunsEachPendingStepOnceAndAgainChangesNothing() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "store")
        _ = try StoreFixture(rootURL: root, modules: [ProbeModule.self])
        let upgraded = try StoreFixture(rootURL: root, creation: .useExisting, modules: [ProbeModuleV2.self])
        let writer = try await upgraded.writer()

        // Act
        let first = try await writer.runPendingMigrations(upgraded.modules, trace: StoreFixture.trace, context: StoreFixture.context)
        let second = try await writer.runPendingMigrations(upgraded.modules, trace: StoreFixture.trace, context: StoreFixture.context)
        let notes = try await upgraded.readers().read { snapshot throws(StoreFailure) in
            try snapshot.query(ProbeNotes.all, NoBindings())
        }

        // Assert
        #expect(first == .migrated(steps: 1, followUps: []))
        #expect(second == .upToDate)
        #expect(notes.value == [])
    }

    /// A module the store does not have yet is created by the owner's migration run as one step, after which its tables
    /// take writes.
    @Test func ownerCreatesAModuleTheStoreDoesNotHaveYet() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "store")
        _ = try StoreFixture(rootURL: root, modules: [])
        let extended = try StoreFixture(rootURL: root, creation: .useExisting, modules: [ProbeModule.self])
        let writer = try await extended.writer()

        // Act
        let outcome = try await writer.runPendingMigrations(extended.modules, trace: StoreFixture.trace, context: StoreFixture.context)
        try await writer.insertProbe(label: "after creation")

        // Assert
        #expect(outcome == .migrated(steps: 1, followUps: []))
        #expect(try await extended.labels() == ["after creation"])
    }

    /// A module whose steps do not lead from version 1 to its current version is refused when the module set is built,
    /// before it can touch a file.
    @Test func moduleWhoseStepsSkipAVersionIsRefused() {
        // Arrange
        let modules: [any SchemaModule.Type] = [ProbeModuleMissingStep.self]

        // Act
        let failure = #expect(throws: SchemaModuleSetError.self) {
            _ = try SchemaModuleSet(modules)
        }

        // Assert
        #expect(failure == .stepsDoNotReachCurrentVersion(ProbeModuleMissingStep.id))
    }

    /// Two modules with one identifier would share one catalog row, so the module set refuses them.
    @Test func twoModulesWithOneIdentifierAreRefused() {
        // Arrange
        let modules: [any SchemaModule.Type] = [ProbeModule.self, ProbeModuleV2.self]

        // Act
        let failure = #expect(throws: SchemaModuleSetError.self) {
            _ = try SchemaModuleSet(modules)
        }

        // Assert
        #expect(failure == .duplicateModule(ProbeModule.id))
    }

    /// A module that needs another module's tables is refused when that module is missing or registered after it, so a
    /// file never exists without the tables its statements touch, and is accepted after it.
    @Test func aModuleIsRefusedUnlessWhatItRequiresIsRegisteredBeforeIt() throws {
        // Arrange
        let missing: [any SchemaModule.Type] = [ProbeDependentModule.self]
        let after: [any SchemaModule.Type] = [ProbeDependentModule.self, ProbeModule.self]
        let before: [any SchemaModule.Type] = [ProbeModule.self, ProbeDependentModule.self]

        // Act
        let withoutIt = #expect(throws: SchemaModuleSetError.self) {
            _ = try SchemaModuleSet(missing)
        }
        let afterIt = #expect(throws: SchemaModuleSetError.self) {
            _ = try SchemaModuleSet(after)
        }
        let accepted = Result { try SchemaModuleSet(before) }

        // Assert
        #expect(withoutIt == .requiredModuleMissing(ProbeDependentModule.id, requires: ProbeModule.id))
        #expect(afterIt == .requiredModuleMissing(ProbeDependentModule.id, requires: ProbeModule.id))
        #expect((try? accepted.get()) != nil)
    }

    /// A registry file written by the newer build: version 2 with raised writers and one row.
    private static func seedRegistry(_ url: URL) async throws {
        let newer = try await SharedDatabase.open(
            url, kind: .registry, modules: try SchemaModuleSet([NoteModuleRaisedWriters.self]), profile: .app,
            build: Builds.newer
        ).database
        try await newer.write { txn throws(StoreFailure) in try txn.execute(NoteInsert.body, "from the new build") }
    }
}

/// The note module at version 2 with an added column and writers not raised.
private enum NoteModuleAddedColumn: SchemaModule {
    /// `note`.
    static let id = NoteModule.id
    /// Version 2.
    static let currentVersion = ProbeVersions.two
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// The note table at version 2.
    static let creation: [StaticString] =
        NoteModule.creation + ["ALTER TABLE note ADD COLUMN mood INTEGER NOT NULL DEFAULT 0"]
    /// The step from version 1.
    static let steps: [MigrationStep] = [
        MigrationStep(from: .first, statements: ["ALTER TABLE note ADD COLUMN mood INTEGER NOT NULL DEFAULT 0"], followUp: .schemaOnly)
    ]
}

/// A module at version 2 that declares no step.
private enum ProbeModuleMissingStep: SchemaModule {
    /// `gap`.
    static let id = SchemaModuleID("gap")
    /// Version 2.
    static let currentVersion = ProbeVersions.two
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// One table.
    static let creation: [StaticString] = ["CREATE TABLE gap (x INTEGER) STRICT"]
    /// No step, although version 2 needs one.
    static let steps: [MigrationStep] = []
}

/// Reads the column the probe module's version 2 adds.
private enum ProbeNotes: StoreQuery {
    /// Every note.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// A note.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT note FROM probe_item ORDER BY id" }
    /// The probe module.
    var module: SchemaModuleID { ProbeModule.id }
}

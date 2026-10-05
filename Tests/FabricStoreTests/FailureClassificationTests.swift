import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// One classification and one policy per storage failure (backbone 5.2, 2.7; C15, C26).
@Suite(.scratchDirectory)
struct FailureClassificationTests {
    /// Each `StoreFailure` case has the class of the backbone 5.2 table, and only `corrupt` depends on the file's
    /// corruption policy: fatal under `salvageReadOnly`, transient under `recreate` (backbone 2.4).
    @Test func everyStoreFailureHasItsFixedClass() throws {
        // Arrange
        let generation = try OwnershipGeneration(1)
        let failures: [StoreFailure] = [
            .fenced(expected: generation, found: generation), .positionMoved, .diskFull, .io(code: 10), .busy, .corrupt,
            .corruptRow(RowLocation(module: .core, column: "c", defect: .missingColumn)),
            .corruptProjection(.searchIndex), .schemaTooNew(.first), .sealingKeyUnavailable(.locked),
            .constraint(ConstraintName(kind: .unique, detail: "d")), .projectionOrder(ProjectionName("P")),
        ]

        // Act
        let salvage = failures.map { $0.failureClass(under: .salvageReadOnly).name }
        let recreate = failures.map { $0.failureClass(under: .recreate).name }

        // Assert
        #expect(
            salvage == [
                .ownershipLost, .localFault, .storageFull, .storageTransient, .storageTransient, .storageFatal, .localFault,
                .storageTransient, .storageFatal, .storageTransient, .localFault, .localFault,
            ])
        #expect(recreate[5] == .storageTransient)
        #expect(zip(salvage, recreate).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset) == [5])
    }

    /// `fenced`, `diskFull`, `io` and `corrupt` leave every savepoint and roll back the whole transaction, while `busy`
    /// and `constraint` may be absorbed by a room's savepoint (backbone 2.7).
    @Test func transactionWideFailuresLeaveEverySavepoint() throws {
        // Arrange
        let generation = try OwnershipGeneration(2)
        let failures: [StoreFailure] = [
            .fenced(expected: generation, found: generation), .diskFull, .io(code: 266), .corrupt, .busy,
            .constraint(ConstraintName(kind: .check, detail: "room")),
        ]

        // Act
        let scopes = failures.map(\.scope)

        // Assert
        #expect(scopes == [.wholeTransaction, .wholeTransaction, .wholeTransaction, .wholeTransaction, .isolatable, .isolatable])
    }

    /// A primary-key violation in a write surfaces as `constraint` of kind `unique` with SQLite's text, and the
    /// transaction's earlier rows roll back with it.
    @Test func constraintViolationInAWriteIsReportedWithItsKindAndRollsBack() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer()

        // Act
        let failure = await #expect(throws: StoreFailure.self) {
            _ = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
                try txn.execute(ProbeInsert.item, Parameters("!r:example.org", "rolled back", Int64(1)), effect: .bookkeeping)
                try txn.execute(ProbeSecretWrite.put, Parameters([UInt8]([1]), SealedBlob(bytes: [1])), effect: .bookkeeping)
                try txn.execute(DuplicateSecret.insert, Parameters([UInt8]([1]), [UInt8]([2])), effect: .bookkeeping)
            }
        }

        // Assert
        #expect(failure == .constraint(ConstraintName(kind: .unique, detail: "UNIQUE constraint failed: probe_secret.row_key")))
        #expect(try await fixture.labels() == [])
    }

    /// A persisted enum code this build does not know is `corruptRow` with `unknownCode`, never decoded as a default
    /// case (DC 2.2).
    @Test func unreadableEnumCodeIsACorruptRowNeverADefault() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer()
        _ = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
            try txn.execute(LifecycleOverwrite.code, Int64(9), effect: .bookkeeping)
        }

        // Act
        let failure = await #expect(throws: StoreFailure.self) {
            _ = try await fixture.readers().read { snapshot throws(StoreFailure) in try snapshot.storeMeta() }
        }

        // Assert
        #expect(failure == .corruptRow(RowLocation(module: .core, column: "lifecycle", defect: .unknownCode(9))))
    }
}

/// Inserts a sealed probe row without upsert, so a second insert of one key violates the primary key.
private enum DuplicateSecret: StoreStatement {
    /// The plain insert.
    case insert

    /// Row key and bytes.
    typealias Bindings = Parameters<[UInt8], [UInt8]>

    /// The SQL.
    var sql: StaticString { "INSERT INTO probe_secret (row_key, value) VALUES (?, ?)" }
    /// The probe module.
    var module: SchemaModuleID { ProbeModule.id }
}

/// Writes an arbitrary lifecycle code (a test-only fault).
private enum LifecycleOverwrite: StoreStatement {
    /// The overwrite.
    case code

    /// The code.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "UPDATE store_meta SET lifecycle = ? WHERE id = 1" }
    /// The core module.
    var module: SchemaModuleID { .core }
}

import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import SQLite3
import Testing

/// BB-A10, storage part: storage failures never delete data (C15, C26, C79). Disk full and I/O errors are faults of the
/// test VFS at an I/O ordinal (docs/TESTING.md "Crash injection"), so every call of a transaction is covered on every
/// run. The `corrupt` part is `CorruptionTests`, the `schemaTooNew` part `SchemaEvolutionTests`; the runtime variant
/// is `FabricRuntimeTests.DiskFullRuntimeTests`, and `FabricIntegrationTests.DiskFullParityTests` checks once that a
/// real full volume fails a write as the test VFS's fault does.
@Suite(.scratchDirectory)
struct StorageFailureTests {
    /// The disk fills at each write of a bulk transaction in turn, from its first to its last: every attempt fails with
    /// `diskFull` at exactly that write, the committed rows, the database file and the log's committed frames stay as
    /// they were, and once space is back the same transaction commits once. A dry run of the transaction on an identical
    /// twin store lists the writes, so a write the matrix missed, or one that failed elsewhere, fails the test.
    @Test func storageFailuresNeverDeleteData() async throws {
        // Arrange
        let plan = try await MatrixStore.dryRun()
        let store = try await MatrixStore.make(named: "matrix")
        let before = try await store.reading()

        // Act
        var outcomes: [MatrixOutcome] = []
        for position in plan.writes {
            outcomes.append(try await store.attempt(.fullUntilReleased, atPosition: position))
        }
        try await store.insertBulk()
        let resumed = try await store.fixture.labels()

        // Assert
        #expect(plan.writes.count >= 4, "the bulk transaction wrote \(plan.writes.count) times")
        #expect(outcomes.map(\.position) == plan.writes)
        #expect(outcomes.allSatisfy { $0.failure == .diskFull }, "\(outcomes.filter { $0.failure != .diskFull })")
        #expect(outcomes.allSatisfy { $0.failedCall == .failed(code: SQLITE_FULL) }, "\(outcomes.filter { $0.failedCall != .failed(code: SQLITE_FULL) })")
        #expect(outcomes.allSatisfy { $0.reading == before }, "\(outcomes.filter { $0.reading != before }.map(\.position))")
        #expect(resumed == before.labels + MatrixStore.bulk)
    }

    /// An I/O error at each call of the bulk transaction in turn (each write and the log's sync) fails it with
    /// `io(code:)` carrying that call's extended code (`SQLITE_IOERR_WRITE`, `SQLITE_IOERR_FSYNC`), which is a transient
    /// storage failure that rolls back the whole transaction (backbone 5.2, 2.7): the committed rows, the database file
    /// and the log's committed frames stay as they were, and the transaction then commits once.
    @Test func ioErrorAtEveryCallIsTransientWithItsCodeAndDeletesNothing() async throws {
        // Arrange
        let plan = try await MatrixStore.dryRun()
        let store = try await MatrixStore.make(named: "matrix")
        let before = try await store.reading()

        // Act
        var outcomes: [MatrixOutcome] = []
        for position in plan.calls {
            outcomes.append(try await store.attempt(.ioError, atPosition: position))
        }
        try await store.insertBulk()
        let resumed = try await store.fixture.labels()

        // Assert
        let codes = plan.calls.map { MatrixStore.ioErrorCode(of: plan.operations[$0]) }
        #expect(plan.calls.contains { MatrixStore.isSync(plan.operations[$0]) })
        #expect(outcomes.map(\.failure) == codes.map { StoreFailure.io(code: $0) })
        #expect(outcomes.map(\.failedCall) == codes.map { SQLiteIOOutcome.failed(code: $0) })
        #expect(outcomes.allSatisfy { $0.failure?.failureClass(under: .salvageReadOnly) == .storageTransient })
        #expect(outcomes.allSatisfy { $0.failure?.scope == .wholeTransaction })
        #expect(outcomes.allSatisfy { $0.reading == before }, "\(outcomes.filter { $0.reading != before }.map(\.position))")
        #expect(resumed == before.labels + MatrixStore.bulk)
    }

    /// BB-A10 storage part, key unavailable: a write that needs the sealing key fails with the typed wait
    /// and leaves the store's rows and file bytes unchanged.
    @Test func unavailableSealingKeyWritesNothing() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer()
        try await writer.insertProbe(label: "kept")
        let fileBefore = try FileBytes.digest(fixture.store.paths.store)
        fixture.keys.makeUnavailable(.interactionRequired)

        // Act
        let failure = await #expect(throws: StoreFailure.self) {
            _ = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
                try txn.execute(ProbeInsert.item, Parameters("!r:example.org", "unsealed part", Int64(1)), effect: .bookkeeping)
                let blob = try txn.seal([1, 2, 3], column: ProbeModule.secretColumn, rowKey: [1])
                try txn.execute(ProbeSecretWrite.put, Parameters([UInt8]([1]), blob), effect: .bookkeeping)
            }
        }

        // Assert
        #expect(failure == .sealingKeyUnavailable(.interactionRequired))
        #expect(try await fixture.labels() == ["kept"])
        #expect(try FileBytes.digest(fixture.store.paths.store) == fileBefore)
    }
}

/// An account store whose root is a test-VFS world, with ten committed probe rows and a writer that checkpoints only
/// when asked, so the only I/O between two ledger readings is the test's own transaction.
private struct MatrixStore {
    /// The labels of the bulk transaction: 24 rows of 2,000 characters, several pages of the log.
    static let bulk = (0..<24).map { "bulk \($0) " + String(repeating: "x", count: 2_000) }

    /// The world over the store's root.
    let world: SQLiteTestWorld
    /// The store.
    let fixture: StoreFixture
    /// Its writer.
    let writer: FencedWriter
    /// The log's size once the ten rows were committed: its committed frames.
    let committedLog: Int

    /// A store under a new scratch folder named `name`, its world registered before the store is created.
    static func make(named name: String) async throws -> MatrixStore {
        let root = try TestScratch.newFolder(named: name)
        let world = try TestStorage.world(at: root)
        let fixture = try StoreFixture(rootURL: root)
        let writer = try await fixture.writer(checkpoints: .manual)
        for index in 0..<10 {
            try await writer.insertProbe(label: "committed \(index)")
        }
        let log = URL(filePath: fixture.store.paths.store.path(percentEncoded: false) + "-wal")
        let size = try FileManager.default.attributesOfItem(atPath: log.path(percentEncoded: false))[.size] as? Int ?? 0
        return MatrixStore(world: world, fixture: fixture, writer: writer, committedLog: size)
    }

    /// The bulk transaction run once without faults on a twin store: its counted calls, by their position in it.
    static func dryRun() async throws -> MatrixPlan {
        let twin = try await make(named: "dry-run")
        let start = twin.world.ledger
        try await twin.insertBulk()
        let calls = twin.world.ledger.since(start).events.filter { $0.role != .directory }
        return MatrixPlan(operations: calls.map(\.operation))
    }

    /// Inserts every bulk label in one transaction.
    func insertBulk() async throws {
        _ = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
            for label in Self.bulk {
                try txn.execute(ProbeInsert.item, Parameters("!bulk:example.org", label, Int64(1)), effect: .bookkeeping)
            }
        }
    }

    /// Runs the bulk transaction with `fault` armed at its call at `position` (from 0), then disarms the world and
    /// frees its disk; what the attempt threw, what became of the faulted call, and the store as it then reads.
    func attempt(_ fault: SQLiteIOFault, atPosition position: Int) async throws -> MatrixOutcome {
        let start = world.ledger
        guard let ordinal = SQLiteIOOrdinal((start.lastOrdinal?.value ?? 0) + 1 + position) else {
            throw MatrixFailure.noOrdinal(position)
        }
        world.arm([SQLiteFaultRule(at: ordinal, fault)])
        let failure: StoreFailure?
        do {
            try await insertBulk()
            failure = nil
        } catch let thrown as StoreFailure {
            failure = thrown
        }
        world.arm([])
        world.releaseFull()
        let call = world.ledger.since(start).events.first { $0.ordinal == ordinal && $0.role != .directory }
        return MatrixOutcome(position: position, failure: failure, failedCall: call?.outcome, reading: try await reading())
    }

    /// The labels, the database file's digest and the digest of the log's committed frames.
    func reading() async throws -> MatrixReading {
        let log = URL(filePath: fixture.store.paths.store.path(percentEncoded: false) + "-wal")
        return MatrixReading(
            labels: try await fixture.labels(), file: try FileBytes.digest(fixture.store.paths.store),
            logFrames: try Data(contentsOf: log).prefix(committedLog))
    }

    /// The extended code an I/O error of `operation` carries.
    static func ioErrorCode(of operation: SQLiteIOOperation) -> Int32 {
        switch operation {
        case .write: SQLITE_IOERR | (3 << 8)
        case .sync: SQLITE_IOERR | (4 << 8)
        case .truncate: SQLITE_IOERR | (6 << 8)
        case .delete, .rename: SQLITE_IOERR | (10 << 8)
        }
    }

    /// Whether `operation` is a sync.
    static func isSync(_ operation: SQLiteIOOperation) -> Bool {
        if case .sync = operation { true } else { false }
    }
}

/// Why a matrix step could not run.
private enum MatrixFailure: Error {
    /// No ordinal names the call at this position.
    case noOrdinal(Int)
}

/// The calls of the bulk transaction's dry run.
private struct MatrixPlan {
    /// Each call's operation, by position.
    let operations: [SQLiteIOOperation]

    /// Every position.
    var calls: [Int] {
        Array(operations.indices)
    }

    /// The positions of the calls a full disk refuses: writes and truncates.
    var writes: [Int] {
        operations.indices.filter { index in
            switch operations[index] {
            case .write, .truncate: true
            case .sync, .delete, .rename: false
            }
        }
    }
}

/// One faulted attempt of the bulk transaction.
private struct MatrixOutcome {
    /// The position of the faulted call.
    let position: Int
    /// What the attempt threw; nil when it committed.
    let failure: StoreFailure?
    /// What became of the faulted call; nil when the attempt never reached it.
    let failedCall: SQLiteIOOutcome?
    /// The store afterwards.
    let reading: MatrixReading
}

/// What a storage failure must leave unchanged.
private struct MatrixReading: Equatable {
    /// Every probe label, in order.
    let labels: [String]
    /// SHA-256 of the database file.
    let file: String
    /// The log's bytes up to the end of its committed frames (fewer when the log was cut short).
    let logFrames: Data
}

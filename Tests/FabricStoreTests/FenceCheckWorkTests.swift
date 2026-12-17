import FabricCore
import FabricSQLite
@testable import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The writer's fence check as counted work (backbone 3.2, 9.1 "Fence check: under 5 µs"; docs/TESTING.md rule 4):
/// every write reads the stored generation once, by the ownership row's integer key, through a statement the writer
/// prepared once.
@Suite(.scratchDirectory)
struct FenceCheckWorkTests {
    /// The fence check's plan seeks the ownership row by its integer primary key and scans nothing.
    @Test func fenceCheckSeeksTheOwnershipRowByItsIntegerKey() throws {
        let store = try StoreFixture.fresh().store
        let connection = try SQLiteConnection(path: store.paths.store.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let plan = try connection.prepareUncached("EXPLAIN QUERY PLAN \(CoreWriterQuery.generation.sql)")
        #expect(try plan.step() == .row)
        #expect(plan.column(at: 3) == .text("SEARCH ownership USING INTEGER PRIMARY KEY (rowid=?)"))
        #expect(try plan.step() == .done)
    }

    /// Between the bodies of the second and third of three empty writes on one writer, the pipeline (the second's
    /// commit counter and `COMMIT`, the third's `BEGIN IMMEDIATE` and fence check) compiles exactly the two
    /// transaction-control scripts, which run uncached, while the fence check and the commit counter come from the
    /// writer's statement cache; and it starts exactly the statements it started between the first and second.
    @Test func writesAfterTheFirstCompileOnlyTheirTransactionControlScripts() async throws {
        let writer = try await StoreFixture.fresh().writer()
        var readings: [PipelineReading] = []

        for _ in 0..<3 {
            readings.append(
                try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
                    PipelineReading(prepared: txn.connectionPreparedStatements, executed: txn.connectionExecutedStatements)
                }.value)
        }

        #expect(readings[2].prepared - readings[1].prepared == 2, "\(readings)")
        #expect(readings[2].executed - readings[1].executed == readings[1].executed - readings[0].executed, "\(readings)")
        #expect(readings[2].executed - readings[1].executed > 0, "\(readings)")
    }
}

/// The writer connection's statement counters at one point of a write's body.
private struct PipelineReading: Sendable {
    /// Statements compiled since the connection opened.
    let prepared: Int64
    /// Statement runs started since the connection opened.
    let executed: Int64
}

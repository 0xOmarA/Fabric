import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Law 11 for the compaction run's interning-residue phase (DC 16 "Interning", DC 17): each of its reads is one seek
/// of a key, so a chunk's cost does not grow with the residue, the job marks of other jobs or the events of the store.
@Suite(.scratchDirectory)
struct InterningResiduePlanTests {
    /// The marks after the run's cursor are a range of `job_mark`'s primary key in key order (no sort), and the
    /// integer's room and whether its event is stored are primary-key seeks of `event_ref` and `event`.
    @Test func interningResidueReadsSeekTheirKeys() throws {
        // Arrange
        let sources = try SourceStatements.scan(root: Repository.root)
        let probe = try StatementPlanProbe(
            at: try TestScratch.newFolder(named: "sync").appending(path: "plans.sqlite"), creating: sources.definitions.map(\.sql))
        defer { probe.close() }
        let residue = sources.statements.filter { $0.file.hasSuffix("Compaction/InterningResidue.swift") }

        // Act
        let plans = try residue.map { statement in try probe.plan(statement.sql).details }

        // Assert
        #expect(residue.count == 3, "\(residue.map(\.sql))")
        #expect(
            Set(plans.flatMap { $0 }) == [
                "SEARCH job_mark USING PRIMARY KEY (job=? AND item>?)",
                "SEARCH event_ref USING INTEGER PRIMARY KEY (rowid=?)",
                "SEARCH event USING INTEGER PRIMARY KEY (rowid=?)",
            ], "\(plans)")
        #expect(plans.allSatisfy { $0.count == 1 }, "\(plans)")
    }
}

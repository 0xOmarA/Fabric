import FabricStore
@testable import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Law 11 for the compaction run's interning-residue phase (DC 16 "Interning", DC 17): each of its reads is one seek
/// of a key, so a chunk's cost does not grow with the residue, the job marks of other jobs or the events of the store.
@Suite(.scratchDirectory)
struct InterningResiduePlanTests {
    /// Over the tables of `work`, the data core and `sync`, the marks after the run's cursor are a range of `job_mark`'s
    /// primary key read in key order (no sort), and the integer's room and whether its event is stored are primary-key
    /// seeks of `event_ref` and `event`.
    @Test func interningResidueReadsSeekTheirKeys() throws {
        // Arrange
        let ddl = (WorkModule.creation + DataCoreModule.creation + SyncModule.creation).map { "\($0)" }
        let probe = try StatementPlanProbe(at: try TestScratch.newFolder(named: "sync").appending(path: "plans.sqlite"), creating: ddl)
        defer { probe.close() }
        let reads = [InterningResidueQuery.after.sql, ResidueEventQuery.room.sql, ResidueEventQuery.stored.sql].map { "\($0)" }

        // Act
        let plans = try reads.map { try probe.plan($0).details }

        // Assert
        #expect(
            plans == [
                ["SEARCH job_mark USING PRIMARY KEY (job=? AND item>?)"],
                ["SEARCH event_ref USING INTEGER PRIMARY KEY (rowid=?)"],
                ["SEARCH event USING INTEGER PRIMARY KEY (rowid=?)"],
            ], "\(plans)")
    }
}

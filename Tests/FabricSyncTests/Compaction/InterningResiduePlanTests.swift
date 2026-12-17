import FabricStore
@testable import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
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
        let store = try SchemaFixture.fresh().store
        let reads = [interningResidueQuery.sql, ResidueEventQuery.room.sql, ResidueEventQuery.stored.sql]
        let plans = try reads.map { try RawStore.texts("EXPLAIN QUERY PLAN \($0)", on: store, column: 3) }

        #expect(
            plans == [
                ["SEARCH job_mark USING PRIMARY KEY (job=? AND item>?)"],
                ["SEARCH event_ref USING INTEGER PRIMARY KEY (rowid=?)"],
                ["SEARCH event USING INTEGER PRIMARY KEY (rowid=?)"],
            ], "\(plans)")
    }
}

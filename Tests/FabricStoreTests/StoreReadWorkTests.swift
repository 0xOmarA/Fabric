import FabricCore
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Testing

/// `StoreReadWork` (agent access 17.3's `accessWork`, CR-W12-109): one store file's tally of the statements its readers
/// ran, the SQLite steps they took and the rows they returned, summed across every reader connection opened on that
/// file and kept apart from every other store's.
@Suite(.scratchDirectory)
struct StoreReadWorkTests {
    /// Two reader pools on one store, each with its own connection, add their snapshots' queries to the store's one
    /// tally: two statements, the steps each snapshot counted, and the rows they returned (three labels, and the one
    /// total recomputed from them). A second store read by no one in between reads nothing.
    @Test func storeTallySumsEveryReaderConnectionOfThatStoreOnly() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let other = try StoreFixture.fresh()
        let writer = try await fixture.writer()
        for label in ["one", "two", "three"] {
            try await writer.insertProbe(label: label)
        }
        let first = try fixture.readers(connections: 1)
        let second = try fixture.readers(connections: 1)
        let otherReaders = try other.readers(connections: 1)
        _ = try await otherReaders.read { snapshot throws(StoreFailure) in try snapshot.query(ProbeLabels.all, NoBindings()) }
        let before = StoreReadWork.of(fixture.store.paths.store).reading
        let otherBefore = StoreReadWork.of(other.store.paths.store).reading

        // Act
        let labelSteps = try await first.read { snapshot throws(StoreFailure) -> Int64 in
            _ = try snapshot.query(ProbeLabels.all, NoBindings())
            return snapshot.statementSteps
        }.value
        let totalSteps = try await second.read { snapshot throws(StoreFailure) -> Int64 in
            _ = try snapshot.query(ProbeTotals.computed, "!probe:example.org")
            return snapshot.statementSteps
        }.value
        let read = StoreReadWork.of(fixture.store.paths.store).reading - before
        let otherRead = StoreReadWork.of(other.store.paths.store).reading - otherBefore

        // Assert
        #expect(labelSteps > 0)
        #expect(totalSteps > 0)
        #expect(read == StoreReadReading(statements: 2, statementSteps: labelSteps + totalSteps, rows: 4))
        #expect(otherRead == .zero)
    }

    /// Interning lookups count like queries: a snapshot that looks up one interned user and one the store never
    /// interned adds two statements, every step the snapshot took and the one row found.
    @Test func interningLookupsCountTheirStatementsStepsAndRows() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh(modules: [DataCoreModule.self, ProbeModule.self])
        let writer = try await fixture.writer()
        let known = try UserId("@known:example.org")
        let unknown = try UserId("@unknown:example.org")
        _ = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
            try txn.intern(known)
        }
        let readers = try fixture.readers(connections: 1)
        let before = StoreReadWork.of(fixture.store.paths.store).reading

        // Act
        let steps = try await readers.read { snapshot throws(StoreFailure) -> Int64 in
            _ = try snapshot.lookup(known)
            _ = try snapshot.lookup(unknown)
            return snapshot.statementSteps
        }.value
        let read = StoreReadWork.of(fixture.store.paths.store).reading - before

        // Assert
        #expect(steps > 0)
        #expect(read == StoreReadReading(statements: 2, statementSteps: steps, rows: 1))
    }
}

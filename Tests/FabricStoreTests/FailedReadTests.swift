import FabricCore
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Testing

/// A read that fails on a row it cannot decode leaves its reader connection ready for the next read, which sees every
/// commit made since: the failure is the one read's, not the connection's.
@Suite(.scratchDirectory)
struct FailedReadTests {
    /// A query fails on its second row, after the first decoded; another connection then commits; the next read of the
    /// same one-connection pool sees that commit. Before the fix the failed statement stayed between two rows, which kept
    /// the connection's snapshot open past the transaction's rollback, so this read still saw the store of the failure.
    @Test func aReadAfterARowThatDidNotDecodeSeesLaterCommits() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer()
        try await writer.insertProbe(label: "one")
        try await writer.insertProbe(label: RefusedLabels.refused)
        let readers = try fixture.readers(connections: 1)
        let failed = await Self.failure(of: readers)
        try await writer.insertProbe(label: "three")

        // Act
        let labels = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(ProbeLabels.all, NoBindings()) }.value

        // Assert
        #expect(failed == RefusedLabels.failure)
        #expect(labels == ["one", RefusedLabels.refused, "three"])
    }

    /// The failure of a read of every label through `RefusedLabels`, nil if it read them all.
    private static func failure(of readers: ReaderPool) async -> StoreFailure? {
        do throws(StoreFailure) {
            _ = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(RefusedLabels.all, NoBindings()) }.value
            return nil
        } catch {
            return error
        }
    }
}

/// Every probe label in insertion order, refusing the label `refused` as a row it cannot decode.
enum RefusedLabels: StoreQuery {
    /// Every label.
    case all

    /// The label the row decoder refuses.
    static let refused = "refused"
    /// The failure it throws for it.
    static let failure = StoreFailure.corruptRow(RowLocation(module: ProbeModule.id, column: "label", defect: .outOfRange))

    /// No parameters.
    typealias Bindings = NoBindings
    /// The label.
    typealias Row = RefusedLabel

    /// The SQL.
    var sql: StaticString { "SELECT label FROM probe_item ORDER BY id" }
    /// The probe module.
    var module: SchemaModuleID { ProbeModule.id }
}

/// One label, any but `RefusedLabels.refused`.
struct RefusedLabel: SQLRowDecodable, Sendable {
    /// The label.
    let label: String

    /// Decodes `label`, refusing `RefusedLabels.refused`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let label = try row.text(0)
        guard label != RefusedLabels.refused else {
            throw RefusedLabels.failure
        }
        self.label = label
    }
}

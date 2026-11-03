import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Testing

/// `access_operation` keeps only the newest 4,096 rows (agent access 4.3, CR-W12-106): each record trims the oldest
/// rows in its own transaction, so the index never grows past the bound however many operations the agent starts.
@Suite(.scratchDirectory)
struct OperationIndexTrimTests {
    /// With the index full, one more record leaves exactly 4,096 rows: the oldest is gone, the next oldest and the new
    /// one are kept.
    @Test func recordPastTheBoundDropsTheOldestRow() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "agent-trim"))
        let file = try await SharedDatabase.open(paths.agentStore, kind: .agentStatus, modules: try SchemaModuleSet.agentStatus, profile: .host)
            .database
        try await file.write { txn throws(StoreFailure) in
            try txn.execute(FillIndex.rows, Int64(AgentStatusStore.retainedAccessOperations))
        }
        let store = try await AgentStatusStore.open(paths, profile: .host)
        let newest = AccessOperationEntry(
            command: try CommandID(bytes: Array(repeating: 0xEE, count: 16)), account: try AccountKey("11111111111111111111111111111111"),
            tool: try CommandTag("send_message"))

        // Act
        try await store.recordAccessOperation(newest)
        let count = try await file.read { txn throws(StoreFailure) in try txn.query(IndexRowCount.all, NoBindings()).first?.count }
        let oldest = try await store.accessOperation(try FillIndex.command(1))
        let nextOldest = try await store.accessOperation(try FillIndex.command(2))
        let recorded = try await store.accessOperation(newest.command)

        // Assert
        #expect(count == Int64(AgentStatusStore.retainedAccessOperations))
        #expect(oldest == nil)
        #expect(nextOldest?.tool.rawValue == "filled")
        #expect(recorded == newest)
    }
}

/// Fills the index with numbered rows in one statement, oldest first: row `i`'s operation ID is `i` as sixteen ASCII
/// digits.
private enum FillIndex: StoreStatement {
    /// Inserts rows 1 to the bound.
    case rows

    /// How many rows.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString {
        """
        WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?)
        INSERT INTO access_operation (operation_id, account_key, tool)
        SELECT CAST(printf('%016d', i) AS BLOB), CAST('11111111111111111111111111111111' AS BLOB), 'filled' FROM n
        """
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }

    /// The operation ID of row `number`.
    static func command(_ number: Int) throws -> CommandID {
        let digits = String(number)
        return try CommandID(bytes: Array((String(repeating: "0", count: 16 - digits.count) + digits).utf8))
    }
}

/// Counts the index's rows.
private enum IndexRowCount: StoreQuery {
    /// Every row.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = RowCount

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM access_operation" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// One count.
private struct RowCount: SQLRowDecodable, Sendable {
    /// The count.
    let count: Int64

    /// Decodes `count`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        count = try row.int64(0)
    }
}

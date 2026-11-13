import FabricCore
@testable import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Testing

/// The agent writes an account's row in `agent.sqlite` only when what the row holds changes. The owner's health flipped
/// between healthy and catching up hundreds of times an hour (2026-11-13); the row stores both as clear, so none of
/// those flips may write it.
@Suite(.scratchDirectory)
struct AgentAccountRowTests {
    /// Writing the ownership and health the row already holds, 100 times over, changes no row; a new problem changes
    /// the one row once, the same problem again nothing, and a new ownership the row once more.
    @Test func writingTheStoredStateAgainChangesNoRow() async throws {
        // Arrange
        let store = try await AgentStatusStore.open(FabricPaths(root: try TestScratch.newFolder(named: "agent-rows")), profile: .host)
        let account = try AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        try await store.writeAccount(account, ownership: .owning, problem: .clear)
        let start = try await Self.changedRows(store)

        // Act
        for _ in 0..<100 {
            try await store.writeAccount(account, ownership: .owning, problem: .clear)
        }
        let afterRepeats = try await Self.changedRows(store)
        try await store.writeAccount(account, ownership: .owning, problem: .problem(.syncStalled))
        try await store.writeAccount(account, ownership: .owning, problem: .problem(.syncStalled))
        let afterProblem = try await Self.changedRows(store)
        try await store.writeAccount(account, ownership: .yielding, problem: .problem(.syncStalled))
        let afterOwnership = try await Self.changedRows(store)

        // Assert
        #expect([afterRepeats - start, afterProblem - afterRepeats, afterOwnership - afterProblem] == [0, 1, 1])
    }

    /// The rows SQLite counted as changed on the store's connection so far.
    private static func changedRows(_ store: AgentStatusStore) async throws -> Int64 {
        try await store.database.read { txn throws(StoreFailure) in
            try txn.query(ChangedRows.read, NoBindings()).first ?? 0
        }
    }
}

/// The connection's change counter.
private enum ChangedRows: StoreQuery {
    /// The read.
    case read

    /// No parameters.
    typealias Bindings = NoBindings
    /// The counter.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT total_changes()" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricMCPRelay
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestStore
import FabricWork
import Foundation
import Testing

/// `CrashMatrix` over the `access_operation` writes of `agent.sqlite` (docs/TESTING.md rule 5, agent access 4.3, 6.3):
/// killed at every boundary of two index writes, once and again in recovery, the file opens and a call's retry, which
/// records its row again, leaves each operation's row exactly once with its account and tool.
@Suite(.scratchDirectory)
struct OperationIndexCrashTests {
    /// Every boundary of the index writes, killed once and twice, recovers to both rows with their account and tool.
    @Test func indexWritesHoldAtEveryBoundaryKilledOnceAndTwice() async throws {
        // Arrange
        let scenario = IndexWrites()

        // Act
        let report = try await CrashMatrix.run(scenario: scenario) { _, entries in
            entries == IndexWrites.entries ? [] : ["the index holds \(entries.map(\.tool.rawValue))"]
        }

        // Assert
        #expect(report.findings.map(\.description) == [])
        #expect(report.boundaries.contains { $0.text.hasPrefix("index.afterRecord") })
    }
}

/// Two operations recorded in the index, each followed by a named point; the recovery is the calls' retry, which
/// records both again.
private struct IndexWrites: CrashScenario {
    /// The two entries.
    static let entries = [
        AccessOperationEntry(
            command: try! CommandID(bytes: Array(repeating: 1, count: 16)), account: try! AccountKey("11111111111111111111111111111111"),
            tool: try! CommandTag("send_message")),
        AccessOperationEntry(
            command: try! CommandID(bytes: Array(repeating: 2, count: 16)), account: try! AccountKey("22222222222222222222222222222222"),
            tool: try! CommandTag("join_conversation")),
    ]

    /// The point after each record.
    var namedPoints: [String] { ["index.afterRecord"] }

    /// The whole state is the file under the root.
    var survivingState: CrashSurvivingState { .underTheRoot }

    /// Creates `agent.sqlite`.
    func seed(_ root: URL) async throws {
        _ = try await AgentStatusStore.open(FabricPaths(root: root), profile: .host).fileID()
    }

    /// Records both entries.
    func operate(_ process: CrashProcess) async throws {
        let store = try await AgentStatusStore.open(FabricPaths(root: process.incarnation.root), profile: .host)
        for (position, entry) in Self.entries.enumerated() {
            try await store.recordAccessOperation(entry)
            if CrashPoint("index.afterRecord", index: position + 1).reach() == .fail {
                throw IndexWriteFailure.injected
            }
        }
    }

    /// Records both again, as the retried calls do, and reads the rows back.
    func recover(_ process: CrashProcess) async throws -> [AccessOperationEntry] {
        let store = try await AgentStatusStore.open(FabricPaths(root: process.incarnation.root), profile: .host)
        for entry in Self.entries {
            try await store.recordAccessOperation(entry)
        }
        var found: [AccessOperationEntry] = []
        for entry in Self.entries {
            if let row = try await store.accessOperation(entry.command) {
                found.append(row)
            }
        }
        return found
    }
}

/// A failure the matrix injects.
private enum IndexWriteFailure: Error {
    /// The named point failed.
    case injected
}

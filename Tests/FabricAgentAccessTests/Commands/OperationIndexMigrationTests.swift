import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Testing

/// `agent.sqlite`'s step from version 1 to 2 (agent access 4.3, CR-W12-106): a file an earlier build created opens in
/// this build without being recreated, gains the empty `access_operation` table, and keeps its file identity.
@Suite(.scratchDirectory)
struct OperationIndexMigrationTests {
    /// A version 1 file opens as itself, keeps its identity, and records and reads an operation.
    @Test func versionOneFileGainsTheOperationIndex() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "agent-v1"))
        let old = try await SharedDatabase.open(paths.agentStore, kind: .agentStatus, modules: try SchemaModuleSet([AgentModuleVersionOne.self]), profile: .host)
            .database
        try await old.write { txn throws(StoreFailure) in try txn.execute(VersionOneFileID.insert, Array(repeating: 7, count: 16)) }
        let entry = AccessOperationEntry(
            command: try CommandID(bytes: Array(repeating: 3, count: 16)), account: try AccountKey("11111111111111111111111111111111"),
            tool: try CommandTag("send_message"))

        // Act
        let store = try await AgentStatusStore.open(paths, profile: .host)
        let before = try await store.accessOperation(entry.command)
        try await store.recordAccessOperation(entry)
        let after = try await store.accessOperation(entry.command)
        let identity = try await store.fileID()

        // Assert
        #expect(store.opening == .opened)
        #expect(before == nil)
        #expect(after == entry)
        #expect(identity.bytes == Array(repeating: 7, count: 16))
    }
}

/// The agent module as version 1 created it, before agent access's operation index.
private enum AgentModuleVersionOne: SchemaModule {
    /// `agent`.
    static let id = SchemaModuleID.agentStatus
    /// Version 1.
    static let currentVersion = SchemaVersion.first
    /// Every build.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build.
    static let minWriterBuild = BuildFloor.anyBuild
    /// Version 1's tables: every table but those versions 2 to 4 add.
    static let creation = Array(AgentModule.creation.dropLast(
        AgentModule.versionTwo.count + AgentModule.versionThree.count + AgentModule.versionFour.count + AgentModule.versionFive.count
            + AgentModule.versionSix.count))
    /// None.
    static let steps: [MigrationStep] = []
}

/// Writes the file identity of a version 1 file.
private enum VersionOneFileID: StoreStatement {
    /// Inserts the identity.
    case insert

    /// The 16 bytes.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString { "INSERT INTO agent_file (id, file_id) VALUES (1, ?)" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

import FabricAccount
import FabricCore
import FabricE2EE
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Testing

// The check reads `LogTap`, which exists in debug builds only (backbone 7.6).
#if DEBUG
/// A registry failure reaches a log line with the account key hash-masked (requirement 8, "Logging"; backbone 7.2): the
/// key is the first 32 hex digits of a hash of the user and device IDs, which anyone who knows them can recompute, so
/// it is an identifier, never shown in clear.
@Suite(.scratchDirectory)
struct RegistryFailureLogTests {
    /// A rollback-marker verdict for an account the registry does not list cannot be recorded; the line names the
    /// failure's case and hides the planted account key, which the full text still holds for the audit bundle.
    @Test func unrecordedRetirementLogsTheAccountKeyHashed() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "registry-log"))
        let registry = try await AccountRegistry.open(paths, writer: .agent, profile: .host, signals: RecordedSignals())
        let planted = try AccountKey("feedface8d1e0000feedface8d1e0000")
        let sink = RegistryRetirements(registry: registry, account: planted)

        // Act
        let lines = await LogTap.listen { tap in
            #expect(await sink.record(.serverAhead) == .notRecorded)
            return tap.records.filter { $0.category == .identity && $0.text.hasPrefix("a rollback-marker verdict could not be recorded") }
        }

        // Assert
        #expect(lines.contains { $0.text.contains(planted.rawValue) })
        #expect(lines.contains { $0.publicText.contains("<mask.hash>") })
        #expect(lines.allSatisfy { !$0.publicText.contains(planted.rawValue) }, "\(lines.map(\.publicText))")
    }
}
#endif

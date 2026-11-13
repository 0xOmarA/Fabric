import FabricCore
import FabricE2EE
import FabricPlatform
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

// The check reads `LogTap`, which exists in debug builds only (backbone 7.6).
#if DEBUG
/// The recovery key is never logged, at any level (requirement 8, "Logging"; backbone 7.3), through the app as it ships
/// against a homeserver with secret storage and key backup (tuwunel and Synapse): the in-process rig of the secrets audit
/// has neither, so this is where the key is made for real.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RecoveryKeyLogCapabilityTests {
    /// Alice sets up recovery with a random key and turns on Back up message keys. No emission the tap heard, private
    /// values included, holds the key the pane showed, written as shown, without its spaces or as its key bytes in
    /// base64; and the export of those emissions (what the unified log shows in clear, through the export's own format
    /// and scan) holds none of them either.
    @Test(arguments: HomeserverKind.allCases) func recoveryKeyNeverReachesTheLogOrTheExport(on server: HomeserverKind) async throws {
        try await LogTap.listen { tap in
            try await SecurityPeers.run(on: server) { scenario, _ in
                // Arrange
                let alice = try await scenario.server.registerUser(prefix: "alice")
                let app = try await scenario.launchApp()
                _ = try await app.signIn(alice)
                try await app.settle(identity: "This Mac verified by its own identity") { $0 == .verified }

                // Act
                let made = try await app.perform(.setUpRecovery(.randomKey))
                let enabled = try await app.perform(.enableBackup)
                guard case .completed(.recoveryKeyCreated(let shown?)) = made else {
                    Issue.record("setting up recovery ended \(made)")
                    return
                }
                let written = shown.revealForRecovery()
                let forms = [written, written.replacing(" ", with: "")] + [RecoveryKeyBytes.base64(of: written)].compactMap { $0 }
                let records = tap.records
                let heard = records.filter { record in forms.contains { record.text.contains($0) } }
                let exported = try Self.export(records)

                // Assert
                #expect(enabled.succeeded, "\(enabled)")
                #expect(forms.count == 3)
                #expect(heard.isEmpty, "emissions holding the recovery key: \(heard.prefix(3).map(\.category))")
                #expect(forms.allSatisfy { !exported.contains($0) })
                #expect(!records.isEmpty)
            }
        }
    }

    /// The text "Export Logs…" writes of `records`: each as the unified log shows it without its private data, through
    /// the export's own line format and secret scan, in a scratch file.
    private static func export(_ records: [LogRecord]) throws -> String {
        let file = try TestScratch.newFolder(named: "recovery-key-export").appending(path: "export.log")
        let entries = records.map { record in
            LogExportEntry(
                date: Date(timeIntervalSince1970: 1_791_000_000), processIdentifier: 1, process: "Fabric", category: record.category.rawValue,
                level: .notice, message: record.publicText)
        }
        _ = try LogExportFile.write(entries, scope: .thisProcess, to: file)
        return try String(contentsOf: file, encoding: .utf8)
    }
}
#endif

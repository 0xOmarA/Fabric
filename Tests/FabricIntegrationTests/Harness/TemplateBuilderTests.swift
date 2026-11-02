import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricTestHarness

/// Tests of how a template database is built (`TemplateBuilder`, ES 1.13.1), on a stand-in for tuwunel
/// (`fake_tuwunel.py --registration`) that journals what it was asked to do, so the build's steps are read exactly and
/// no real server pays for its start.
@Suite(.scratchDirectory)
struct TemplateBuilderTests {
    /// A template is built by a start that registers the operator and one more start after it, which settles the
    /// database (a clone of an unsettled one replays its write-ahead log at every start); the template names the
    /// account the registration answered and lives in the machine's cache.
    @Test func templateIsSettledByASecondStartAfterTheOperatorRegistered() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "machine")
        let standIn = try StandInServer.write(named: "stand-in-tuwunel", in: folder, script: StandInServer.registering())
        let cache = folder.appending(path: "cache", directoryHint: .isDirectory)
        let environment = HarnessEnvironment(
            variables: ProcessInfo.processInfo.environment.merging([
                "FABRIC_TUWUNEL": standIn.path(percentEncoded: false), "FABRIC_CACHE_DIR": cache.path(percentEncoded: false),
            ]) { _, new in new })

        // Act
        let template = try await TemplateStore().template(for: ServerConfiguration(), environment: environment)

        // Assert
        let built = template.database.deletingLastPathComponent()
        let journal = try String(contentsOf: built.appending(path: "journal"), encoding: .utf8)
        #expect(journal.split(separator: "\n") == ["launch", "register operator", "launch"])
        #expect(template.operatorAccount.userID.rawValue == "@operator:fabric.test")
        #expect(template.operatorAccount.accessToken == "stand-in-token")
        #expect(built.path(percentEncoded: false) == (try TemplateStore.folder(for: ServerConfiguration(), environment: environment)).path(percentEncoded: false))
    }
}

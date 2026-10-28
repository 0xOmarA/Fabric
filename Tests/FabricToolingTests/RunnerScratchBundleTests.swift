import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test.sh platform` and the scratch bundles LaunchServices registers: the start of a run unregisters every
/// copy earlier runs left and deletes those in run folders, refusing the run while one stays registered, and the end of
/// a run unregisters and deletes whatever of its own a check's teardown left. Everything runs against `RunnerStandIns`,
/// whose `lsregister` stands in for LaunchServices, so the real database is never touched.
@Suite(.scratchDirectory)
struct RunnerScratchBundleTests {
    /// A copy that stays registered after `lsregister -u` refuses the run before anything is built, naming the copy,
    /// and releases the run lock.
    @Test func runStartIsRefusedWhileAnEarlierScratchCopyStaysRegistered() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let stuck = repository.scratch.appending(path: "other-clone/FabricPlatformTest.app")
        try FileManager.default.createDirectory(
            at: stuck.appending(path: "Contents"), withIntermediateDirectories: true)
        let stuckPath = try repository.register("app.fabric.mac.platformtest", at: stuck)
        let environment = repository.environment.merging([
            "FAKE_DRIVER_ACCESSIBILITY": "granted", "FAKE_DRIVER_JOURNAL": #"{"entries":{"settings":[]}}"#,
            "FAKE_LS_KEEPS_REGISTRATIONS": "1",
        ]) { _, new in new }

        // Act
        let result = try Tooling.run(repository.runner, arguments: ["platform", "--opt-in"], environment: environment)

        // Assert
        #expect(result.status == 1)
        #expect(
            result.standardError.contains(
                "test.sh: FAILURE LaunchServices still lists the scratch bundle \(stuckPath) after lsregister -u"))
        #expect(
            result.standardError.contains(
                "scratch bundles left by an earlier run could not be unregistered and deleted, so no check starts"))
        #expect(try repository.lines(of: repository.swiftLog).isEmpty)
        #expect(!repository.holdsPlatformLock)
    }

}

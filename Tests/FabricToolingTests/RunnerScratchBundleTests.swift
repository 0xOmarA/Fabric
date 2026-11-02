import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test.sh platform` and the scratch bundles LaunchServices registers: the start of a run unregisters every
/// copy earlier runs left and deletes those in run folders, refusing the run while one stays registered, and the end of
/// a run unregisters and deletes whatever of its own a check's teardown left. Everything runs against `RunnerStandIns`,
/// whose `lsregister` stands in for LaunchServices, so the real database is never touched.
@Suite(.scratchDirectory)
struct RunnerScratchBundleTests {
    /// Copies of a scratch bundle that earlier runs left registered are unregistered before anything is built, the one
    /// in a run folder is deleted, a copy elsewhere (another clone) is only unregistered, and a bundle under another
    /// identifier is left alone; the run then passes in the four ticks of a granted run.
    @Test func runStartUnregistersEarlierScratchCopiesAndDeletesThoseInRunFolders() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        let inRunFolder = repository.runRoot.appending(path: "20260101-000000-1/platform/FabricPlatformTest.app")
        let elsewhere = repository.scratch.appending(path: "other-clone/FabricPlatformPermission.app")
        let unrelated = repository.scratch.appending(path: "Fabric Test Driver.app")
        for bundle in [inRunFolder, elsewhere, unrelated] {
            try FileManager.default.createDirectory(at: bundle.appending(path: "Contents"), withIntermediateDirectories: true)
        }
        let inRunFolderPath = try repository.register("app.fabric.mac.platformtest", at: inRunFolder)
        let elsewherePath = try repository.register("app.fabric.mac.platformtest.permission", at: elsewhere)
        let unrelatedPath = try repository.register("app.fabric.mac.testdriver", at: unrelated)
        let environment = repository.environment.merging([
            "FAKE_DRIVER_ACCESSIBILITY": "granted", "FAKE_DRIVER_JOURNAL": #"{"entries":{"settings":[]}}"#,
        ]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["platform", "--opt-in"], environment: environment)
        let unregistered = try repository.lines(of: repository.lsregisterLog).filter { $0.hasPrefix("-u ") }
        let registrations = try repository.lines(of: repository.launchServicesDatabase)

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(unregistered.contains("-u \(inRunFolderPath)"))
        #expect(unregistered.contains("-u \(elsewherePath)"))
        #expect(!unregistered.contains { $0.hasSuffix("Fabric Test Driver.app") })
        #expect(registrations == ["app.fabric.mac.testdriver\t\(unrelatedPath)"])
        #expect(!FileManager.default.fileExists(atPath: inRunFolder.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: elsewhere.path(percentEncoded: false)))
        #expect(try repository.driverTicks() == 4)
    }

    /// A scratch bundle a check's teardown left registered and on disk is unregistered and deleted at the end of the
    /// run, with a notice, and the run still passes.
    @Test func runEndUnregistersAndDeletesTheScratchBundleACheckLeftBehind() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        let environment = repository.environment.merging([
            "FAKE_DRIVER_ACCESSIBILITY": "granted", "FAKE_DRIVER_JOURNAL": #"{"entries":{"settings":[]}}"#,
            "FAKE_SWIFT_LEAVES_SCRATCH_BUNDLE": "1",
        ]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["platform", "--opt-in"], environment: environment)
        let unregistered = try repository.lines(of: repository.lsregisterLog).filter { $0.hasPrefix("-u ") }
        let registrations = try repository.lines(of: repository.launchServicesDatabase)
        let runFolders = try FileManager.default.contentsOfDirectory(atPath: repository.runRoot.path(percentEncoded: false))
        let leftOnDisk = runFolders
            .map { repository.runRoot.appending(path: "\($0)/platform/FabricPlatformTest.app") }
            .filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardError.contains("test.sh: NOTICE a check left the scratch bundle "))
        #expect(unregistered.contains { $0.hasSuffix("/platform/FabricPlatformTest.app") })
        #expect(registrations.isEmpty)
        #expect(leftOnDisk.isEmpty)
    }

    /// A copy that stays registered after `lsregister -u` refuses the run before anything is built, naming the copy,
    /// and releases the run lock.
    @Test func runStartIsRefusedWhileAnEarlierScratchCopyStaysRegistered() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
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
        let result = try await Tooling.run(repository.runner, arguments: ["platform", "--opt-in"], environment: environment)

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

import Foundation
import Testing

/// `scripts/test.sh platform` around its interface driver: the machine-wide run lock that keeps two platform runs from
/// changing the Mac's settings at once, the journal location it insists on, and the settings it names when a missing
/// Accessibility grant keeps it from restoring them. Everything runs against `RunnerStandIns`, with a scratch `HOME`
/// and a fake driver, so nothing here starts the real driver or changes a setting.
struct RunnerDriverStartTests {
    /// A lock whose runner is alive refuses the run before the driver is assembled (so a running driver's bundle is
    /// never replaced), names the holder, and stays in place.
    @Test func secondRunIsRefusedWhileAnotherLiveRunHoldsTheMachineWideLock() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let holder = String(ProcessInfo.processInfo.processIdentifier)
        try FileManager.default.createDirectory(at: repository.platformState, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: repository.platformLock.path(percentEncoded: false), withDestinationPath: holder)

        // Act
        let result = try Tooling.run(repository.runner, arguments: ["platform", "--opt-in"], environment: repository.environment)
        let lock = try FileManager.default.destinationOfSymbolicLink(atPath: repository.platformLock.path(percentEncoded: false))

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("another platform run holds \(repository.platformLock.path(percentEncoded: false)) (pid \(holder):"))
        #expect(try repository.lines(of: repository.bundleLog).isEmpty)
        #expect(lock == holder)
    }

    /// Without the grant, every setting an earlier run left journaled is named as a failure beside the grant
    /// instruction, the driver is told to quit and the lock is released.
    @Test func untrustedDriverRefusalNamesEverySettingStillJournaled() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let journal = #"{"entries":{"settings":[{"focus":{"state":"doNotDisturb"}},{"loginItem":{"name":"Fabric Platform Test","state":"on"}}]}}"#
        let environment = repository.environment.merging([
            "FAKE_DRIVER_ACCESSIBILITY": "notGranted", "FAKE_DRIVER_JOURNAL": journal,
        ]) { _, new in new }
        let failure = "test.sh: FAILURE a setting an earlier run changed stays changed and cannot be restored without the grant: "

        // Act
        let result = try Tooling.run(repository.runner, arguments: ["platform", "--opt-in"], environment: environment)
        let lockRemains = (try? FileManager.default.destinationOfSymbolicLink(atPath: repository.platformLock.path(percentEncoded: false))) != nil

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains(failure + #"{"focus":{"state":"doNotDisturb"}}"#))
        #expect(result.standardError.contains(failure + #"{"loginItem":{"name":"Fabric Platform Test","state":"on"}}"#))
        #expect(result.standardError.contains("Accessibility is not granted to the test driver"))
        #expect(result.standardError.contains("Grant the stand-in driver."))
        #expect(try repository.lines(of: repository.bundleLog).count == 1)
        #expect(!lockRemains)
    }

    /// Without the grant and with nothing journaled, only the grant instruction is shown.
    @Test func untrustedDriverRefusalWithAnEmptyJournalNamesNoSetting() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let environment = repository.environment.merging([
            "FAKE_DRIVER_ACCESSIBILITY": "notGranted", "FAKE_DRIVER_JOURNAL": #"{"entries":{"settings":[]}}"#,
        ]) { _, new in new }

        // Act
        let result = try Tooling.run(repository.runner, arguments: ["platform", "--opt-in"], environment: environment)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("Accessibility is not granted to the test driver"))
        #expect(!result.standardError.contains("FAILURE"))
    }

    /// A driver that journals anywhere but beside the machine-wide lock (an old build journaling under `build/`) is
    /// refused before anything else, so no run ever restores from or writes to a journal another checkout cannot see.
    @Test func driverJournalingOutsideTheMachineWideFolderIsRefused() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let elsewhere = repository.scratch.appending(path: "repo/build/Fabric Test Driver.journal.jsonl").path(percentEncoded: false)
        let environment = repository.environment.merging([
            "FAKE_DRIVER_ACCESSIBILITY": "granted", "FAKE_DRIVER_JOURNAL": #"{"entries":{"settings":[]}}"#,
            "FAKE_DRIVER_JOURNAL_PATH": elsewhere,
        ]) { _, new in new }

        // Act
        let result = try Tooling.run(repository.runner, arguments: ["platform", "--opt-in"], environment: environment)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("the test driver journals settings in \(elsewhere), not in "))
        #expect(try repository.lines(of: repository.swiftLog).isEmpty)
    }
}

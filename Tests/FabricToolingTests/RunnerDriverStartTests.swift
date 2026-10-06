import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test.sh platform` around its interface driver: the machine-wide run lock that keeps two platform runs from
/// changing the Mac's settings at once, the journal location it insists on, the settings it names when a missing
/// Accessibility grant keeps it from restoring them, the restores at the start and end of a granted run (any answer
/// but a complete `restored` report fails the run loudly), and a replacement driver a check started after the first
/// one died. Everything runs against `RunnerStandIns`, with a scratch `HOME` and a fake driver, so nothing here starts
/// the real driver or changes a setting.
@Suite(.scratchDirectory)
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

    /// A start-of-run restore the driver answers with `failed` (its journal cannot be rewritten) refuses the run before
    /// anything is built, naming the answer and every setting still in the journal, and releases the lock.
    @Test func startOfRunRestoreAnsweredWithFailedRefusesTheRunNamingTheJournaledSettings() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        try FileManager.default.createDirectory(at: repository.platformState, withIntermediateDirectories: true)
        try #"{"focus":{"state":"doNotDisturb"}}"#.appending("\n")
            .write(to: repository.platformState.appending(path: "settings-journal.jsonl"), atomically: true, encoding: .utf8)
        let environment = repository.environment.merging([
            "FAKE_DRIVER_ACCESSIBILITY": "granted", "FAKE_DRIVER_JOURNAL": #"{"entries":{"settings":[]}}"#,
            "FAKE_DRIVER_RESTORES": #"[{"failed":{"reason":"the journal cannot be rewritten"}}]"#,
        ]) { _, new in new }

        // Act
        let result = try Tooling.run(repository.runner, arguments: ["platform", "--opt-in"], environment: environment)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test.sh: FAILURE these settings changed by the test driver could not be restored:"))
        #expect(result.standardError.contains("the journal cannot be rewritten"))
        #expect(result.standardError.contains(#"  - {"focus":{"state":"doNotDisturb"}}"#))
        #expect(result.standardError.contains("settings left changed by an earlier run could not be restored, so no check starts"))
        #expect(try repository.lines(of: repository.swiftLog).isEmpty)
        #expect(!repository.holdsPlatformLock)
    }

    /// An end-of-run restore the driver answers with `accessibilityNotGranted` (the grant was revoked mid-run) fails
    /// the run with a FAILURE line and records the restore as incomplete in the summary.
    @Test func finalRestoreAnsweredWithAccessibilityNotGrantedFailsTheRunAndRecordsAnIncompleteRestore() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let environment = repository.environment.merging([
            "FAKE_DRIVER_ACCESSIBILITY": "granted", "FAKE_DRIVER_JOURNAL": #"{"entries":{"settings":[]}}"#,
            "FAKE_DRIVER_RESTORES": #"""
                [{"restored":{"report":{"restored":[],"dropped":[],"remaining":[]}}},
                 {"accessibilityNotGranted":{"instruction":"Grant the stand-in driver again."}}]
                """#,
        ]) { _, new in new }

        // Act
        let result = try Tooling.run(repository.runner, arguments: ["platform", "--opt-in"], environment: environment)
        let summary = try repository.platformSummary()

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test.sh: FAILURE these settings changed by the test driver could not be restored:"))
        #expect(result.standardError.contains("Grant the stand-in driver again."))
        #expect(summary == PlatformRunSummary(outcome: .failed, settingsRestore: .incomplete))
        #expect(!repository.holdsPlatformLock)
    }

    /// A granted run whose restores both answer `restored` with nothing remaining runs the suite and passes with a
    /// complete restore.
    @Test func grantedRunWhoseRestoresAllSucceedPassesWithACompleteRestore() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let environment = repository.environment.merging([
            "FAKE_DRIVER_ACCESSIBILITY": "granted", "FAKE_DRIVER_JOURNAL": #"{"entries":{"settings":[]}}"#,
        ]) { _, new in new }

        // Act
        let result = try Tooling.run(repository.runner, arguments: ["platform", "--opt-in"], environment: environment)
        let summary = try repository.platformSummary()

        // Assert
        #expect(result.status == 0)
        #expect(!result.standardError.contains("FAILURE"))
        #expect(try repository.lines(of: repository.swiftLog).contains { $0.hasPrefix("test ") && $0.contains("--filter FabricPlatformChecks") })
        #expect(summary == PlatformRunSummary(outcome: .passed, settingsRestore: .complete))
        #expect(!repository.holdsPlatformLock)
    }

    /// When the run's driver dies mid-suite and a check starts a replacement on the same channel, the final restore
    /// and quit go to the replacement, which has answered and exited before the run (and its lock) ends.
    @Test func replacementDriverStartedMidSuiteAnswersTheFinalRestoreAndIsGoneWhenTheRunEnds() throws {
        // Arrange
        let repository = try RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let environment = repository.environment.merging([
            "FAKE_DRIVER_ACCESSIBILITY": "granted", "FAKE_DRIVER_JOURNAL": #"{"entries":{"settings":[]}}"#,
            "FAKE_DRIVER_EXIT_AFTER_RESTORES": "1", "FAKE_SWIFT_RESTARTS_DRIVER": "1",
        ]) { _, new in new }

        // Act
        let result = try Tooling.run(repository.runner, arguments: ["platform", "--opt-in"], environment: environment)
        let replacements = try repository.lines(of: repository.driverLog).compactMap { Int32($0) }
        let summary = try repository.platformSummary()

        // Assert
        #expect(result.status == 0)
        #expect(!result.standardError.contains("FAILURE"))
        #expect(replacements.count == 1)
        #expect(replacements.allSatisfy { kill($0, 0) != 0 })
        #expect(summary == PlatformRunSummary(outcome: .passed, settingsRestore: .complete))
        #expect(!repository.holdsPlatformLock)
    }
}

/// The `_run` entry of the summary `scripts/test.sh platform` writes to `build/platform-facts-summary.json`.
struct PlatformRunSummary: Decodable, Equatable {
    /// Whether the platform suite passed.
    let outcome: Outcome
    /// Whether the final restore put every setting back.
    let settingsRestore: SettingsRestore

    /// The run's result.
    enum Outcome: String, Decodable {
        /// Every check passed and every restore was complete.
        case passed
        /// A check failed or a setting stayed changed.
        case failed
    }

    /// The final restore's result.
    enum SettingsRestore: String, Decodable {
        /// Every journaled setting was restored or its target is gone.
        case complete
        /// A setting stays changed, or the driver did not answer with a complete report.
        case incomplete
    }
}

/// The summary file around `PlatformRunSummary`.
private struct PlatformSummaryFile: Decodable {
    /// The run's entry.
    let run: PlatformRunSummary

    /// The summary's key for the run's entry.
    enum CodingKeys: String, CodingKey {
        /// The `_run` key, named so no check's identifier can collide with it.
        case run = "_run"
    }
}

/// Reading what the runner left behind.
extension RunnerStandIns {
    /// Whether the machine-wide run lock is still in place.
    var holdsPlatformLock: Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: platformLock.path(percentEncoded: false))) != nil
    }

    /// The `_run` entry of the summary the runner copied into the repository's `build/` folder.
    func platformSummary() throws -> PlatformRunSummary {
        let file = runner.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "build/platform-facts-summary.json")
        return try JSONDecoder().decode(PlatformSummaryFile.self, from: Data(contentsOf: file)).run
    }
}

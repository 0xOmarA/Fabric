import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test.sh platform` around its interface driver: the machine-wide run lock that keeps two platform runs from
/// changing the Mac's settings at once, the journal location it insists on, the settings it names when a missing
/// Accessibility grant keeps it from restoring them, the restores at the start and end of a granted run (any answer
/// but a complete `restored` report fails the run loudly), and a replacement driver a check started after the first
/// one died. Everything runs against `RunnerStandIns`, with a scratch `HOME` and its scripted driver, which answers
/// inside the runner's driver ticks, so nothing here starts the real driver, changes a setting or waits on a clock,
/// and every test asserts the exact ticks its exchanges took.
@Suite(.scratchDirectory)
struct RunnerDriverStartTests {
    /// A lock whose runner is alive refuses the run before the driver is assembled (so a running driver's bundle is
    /// never replaced), names the holder, and stays in place.
    @Test func secondRunIsRefusedWhileAnotherLiveRunHoldsTheMachineWideLock() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let holder = String(ProcessInfo.processInfo.processIdentifier)
        try FileManager.default.createDirectory(at: repository.platformState, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: repository.platformLock.path(percentEncoded: false), withDestinationPath: holder)

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["platform", "--opt-in"], environment: repository.environment)
        let lock = try FileManager.default.destinationOfSymbolicLink(atPath: repository.platformLock.path(percentEncoded: false))

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("another platform run holds \(repository.platformLock.path(percentEncoded: false)) (pid \(holder):"))
        #expect(try repository.lines(of: repository.bundleLog).isEmpty)
        #expect(lock == holder)
    }

    /// Without the grant, every setting an earlier run left journaled is named as a failure beside the grant
    /// instruction, the driver is told to quit (its hello takes the first tick, its quit the second) and the lock is
    /// released; nothing is built.
    @Test func untrustedDriverRefusalNamesEveryJournaledSettingAndQuitsTheDriver() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        let journal = #"{"entries":{"settings":[{"focus":{"state":"doNotDisturb"}},{"loginItem":{"name":"Fabric Platform Test","state":"on"}}]}}"#
        let environment = repository.environment.merging([
            "FAKE_DRIVER_ACCESSIBILITY": "notGranted", "FAKE_DRIVER_JOURNAL": journal,
        ]) { _, new in new }
        let failure = "test.sh: FAILURE a setting an earlier run changed stays changed and cannot be restored without the grant: "

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["platform", "--opt-in"], environment: environment)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains(failure + #"{"focus":{"state":"doNotDisturb"}}"#))
        #expect(result.standardError.contains(failure + #"{"loginItem":{"name":"Fabric Platform Test","state":"on"}}"#))
        #expect(result.standardError.contains("Accessibility is not granted to the test driver"))
        #expect(result.standardError.contains("Grant the stand-in driver."))
        #expect(try repository.lines(of: repository.bundleLog).count == 1)
        #expect(try repository.driverRequests() == ["quit"])
        #expect(try repository.driverTicks() == 2)
        #expect(try repository.liveDrivers().isEmpty)
        #expect(try repository.lines(of: repository.swiftLog).isEmpty)
        #expect(!repository.holdsPlatformLock)
    }

    /// Without the grant and with nothing journaled, only the grant instruction is shown, and the driver still quits.
    @Test func untrustedDriverRefusalWithNothingJournaledNamesOnlyTheGrant() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        let environment = repository.environment.merging([
            "FAKE_DRIVER_ACCESSIBILITY": "notGranted", "FAKE_DRIVER_JOURNAL": #"{"entries":{"settings":[]}}"#,
        ]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["platform", "--opt-in"], environment: environment)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("Accessibility is not granted to the test driver"))
        #expect(!result.standardError.contains("FAILURE"))
        #expect(try repository.driverRequests() == ["quit"])
        #expect(try repository.driverTicks() == 2)
        #expect(!repository.holdsPlatformLock)
    }

    /// A driver that journals anywhere but beside the machine-wide lock (an old build journaling under `build/`) is
    /// refused right after its hello, before any restore, and quit; nothing is built and the lock is released.
    @Test func driverJournalingElsewhereIsRefusedAfterItsHelloAndQuit() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        let elsewhere = repository.scratch.appending(path: "repo/build/Fabric Test Driver.journal.jsonl").path(percentEncoded: false)
        let environment = repository.environment.merging([
            "FAKE_DRIVER_ACCESSIBILITY": "granted", "FAKE_DRIVER_JOURNAL": #"{"entries":{"settings":[]}}"#,
            "FAKE_DRIVER_JOURNAL_PATH": elsewhere,
        ]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["platform", "--opt-in"], environment: environment)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("the test driver journals settings in \(elsewhere), not in "))
        #expect(try repository.driverRequests() == ["quit"])
        #expect(try repository.driverTicks() == 2)
        #expect(try repository.lines(of: repository.swiftLog).isEmpty)
        #expect(!repository.holdsPlatformLock)
    }

    /// A start-of-run restore the driver answers with `failed` (its journal cannot be rewritten) refuses the run before
    /// anything is built, naming the answer and every setting still in the journal, quits the driver and releases
    /// the lock: hello, restore and quit take one tick each.
    @Test func failedStartOfRunRestoreRefusesTheRunNamingTheJournaledSettings() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        try FileManager.default.createDirectory(at: repository.platformState, withIntermediateDirectories: true)
        try #"{"focus":{"state":"doNotDisturb"}}"#.appending("\n")
            .write(to: repository.platformState.appending(path: "settings-journal.jsonl"), atomically: true, encoding: .utf8)
        let environment = repository.environment.merging([
            "FAKE_DRIVER_ACCESSIBILITY": "granted", "FAKE_DRIVER_JOURNAL": #"{"entries":{"settings":[]}}"#,
            "FAKE_DRIVER_RESTORES": #"[{"failed":{"reason":"the journal cannot be rewritten"}}]"#,
        ]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["platform", "--opt-in"], environment: environment)

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test.sh: FAILURE these settings changed by the test driver could not be restored:"))
        #expect(result.standardError.contains("the journal cannot be rewritten"))
        #expect(result.standardError.contains(#"  - {"focus":{"state":"doNotDisturb"}}"#))
        #expect(result.standardError.contains("settings left changed by an earlier run could not be restored, so no check starts"))
        #expect(try repository.driverRequests() == ["restoreAll", "quit"])
        #expect(try repository.driverTicks() == 3)
        #expect(try repository.lines(of: repository.swiftLog).isEmpty)
        #expect(!repository.holdsPlatformLock)
    }

    /// An end-of-run restore the driver answers with `accessibilityNotGranted` (the grant was revoked mid-run) fails
    /// the run with a FAILURE line and records the restore as incomplete in the summary; the driver still quits.
    @Test func finalRestoreWithoutTheGrantFailsTheRunAndRecordsAnIncompleteRestore() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        let environment = repository.environment.merging([
            "FAKE_DRIVER_ACCESSIBILITY": "granted", "FAKE_DRIVER_JOURNAL": #"{"entries":{"settings":[]}}"#,
            "FAKE_DRIVER_RESTORES": #"""
                [{"restored":{"report":{"restored":[],"dropped":[],"remaining":[]}}},
                 {"accessibilityNotGranted":{"instruction":"Grant the stand-in driver again."}}]
                """#,
        ]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["platform", "--opt-in"], environment: environment)
        let summary = try repository.platformSummary()

        // Assert
        #expect(result.status == 1)
        #expect(result.standardError.contains("test.sh: FAILURE these settings changed by the test driver could not be restored:"))
        #expect(result.standardError.contains("Grant the stand-in driver again."))
        #expect(summary == PlatformRunSummary(outcome: .failed, settingsRestore: .incomplete))
        #expect(try repository.driverRequests() == ["restoreAll", "restoreAll", "quit"])
        #expect(try repository.driverTicks() == 4)
        #expect(!repository.holdsPlatformLock)
    }

    /// A granted run whose restores both answer `restored` with nothing remaining runs the suite and passes with a
    /// complete restore. Each exchange is answered at its first tick: the hello, the restore before the suite, the
    /// one after it and the quit make four ticks; the driver is gone after its quit, so the runner waits no further
    /// tick, signals nothing and never pauses.
    @Test func grantedRunRestoresEverySettingInExactDriverTicks() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        let environment = repository.environment.merging([
            "FAKE_DRIVER_ACCESSIBILITY": "granted", "FAKE_DRIVER_JOURNAL": #"{"entries":{"settings":[]}}"#,
        ]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["platform", "--opt-in"], environment: environment)
        let summary = try repository.platformSummary()

        // Assert
        #expect(result.status == 0)
        #expect(!result.standardError.contains("FAILURE"))
        #expect(try repository.lines(of: repository.swiftLog).contains { $0.hasPrefix("test ") && $0.contains("--filter FabricPlatformChecks") })
        #expect(summary == PlatformRunSummary(outcome: .passed, settingsRestore: .complete))
        #expect(try repository.driverRequests() == ["restoreAll", "restoreAll", "quit"])
        #expect(try repository.driverTicks() == 4)
        #expect(try repository.driverSignals().isEmpty)
        #expect(try repository.lines(of: repository.sleepLog).isEmpty)
        #expect(try repository.liveDrivers().isEmpty)
        #expect(!repository.holdsPlatformLock)
    }

    /// When the run's driver dies mid-suite and a check launches a replacement on the same channel, the final restore
    /// and the quit go to the replacement, which is gone when the run (and its lock) ends: no driver is left alive and
    /// none needed a signal. The replacement says hello and answers the restore in one tick, so the run takes four.
    @Test func replacementDriverAnswersTheFinalRestoreAndQuitAndNoDriverOutlivesTheRun() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        let environment = repository.environment.merging([
            "FAKE_DRIVER_ACCESSIBILITY": "granted", "FAKE_DRIVER_JOURNAL": #"{"entries":{"settings":[]}}"#,
            "FAKE_DRIVER_EXIT_AFTER_RESTORES": "1", "FAKE_SWIFT_RESTARTS_DRIVER": "1",
        ]) { _, new in new }

        // Act
        let result = try await Tooling.run(repository.runner, arguments: ["platform", "--opt-in"], environment: environment)
        let replacements = try repository.lines(of: repository.driverLog).compactMap { Int($0) }
        let summary = try repository.platformSummary()

        // Assert
        #expect(result.status == 0)
        #expect(!result.standardError.contains("FAILURE"))
        #expect(replacements.count == 1)
        let replacement = try #require(replacements.first)
        #expect(try repository.driverAnswerers() == [replacement - 1, replacement, replacement])
        #expect(try repository.driverTicks() == 4)
        #expect(try repository.driverSignals().isEmpty)
        #expect(try repository.liveDrivers().isEmpty)
        #expect(summary == PlatformRunSummary(outcome: .passed, settingsRestore: .complete))
        #expect(!repository.holdsPlatformLock)
    }

    /// A driver that answers `quit` but stays alive is given exactly fifty ticks (five seconds) to exit, then sent
    /// SIGTERM, given one second, and sent SIGKILL when it survived; afterwards no driver is alive and the channel is
    /// forgotten. Run on scripts/lib/platform-driver.sh directly, since no ordinary run reaches it.
    @Test func driverThatAnswersQuitButLingersIsKilledAfterFiftyTicks() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        let environment = repository.environment.merging([
            "FAKE_DRIVER_ACCESSIBILITY": "granted", "FAKE_DRIVER_JOURNAL": #"{"entries":{"settings":[]}}"#,
            "FAKE_DRIVER_LINGERS": "1", "FAKE_DRIVER_IGNORES_TERM": "1",
        ]) { _, new in new }

        // Act
        let result = try await repository.runDriverLibrary(
            "driver_launch /stand-in \"$DRIVER_CHANNEL\"\ndriver_quit\necho \"channel=[$DRIVER_CHANNEL]\"",
            environment: environment)
        let pid = try #require(repository.lines(of: repository.driverState.appending(path: "launches.log")).first)

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardOutput == "channel=[]\n")
        #expect(try repository.driverRequests() == ["quit"])
        #expect(try repository.driverTicks() == 51)
        #expect(try repository.driverSignals() == ["TERM \(pid)", "KILL \(pid)"])
        #expect(try repository.lines(of: repository.sleepLog) == ["1"])
        #expect(try repository.liveDrivers().isEmpty)
    }

    /// A request nobody answers while its driver lives is given up after exactly ten ticks per second of its deadline,
    /// and fails; a driver that honours SIGTERM then needs no SIGKILL.
    @Test func requestNobodyAnswersIsGivenUpAfterTenTicksPerSecondOfItsDeadline() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        let environment = repository.environment.merging(["FAKE_DRIVER_MUTE": "1"]) { _, new in new }

        // Act
        let result = try await repository.runDriverLibrary(
            "driver_launch /stand-in \"$DRIVER_CHANNEL\"\nif driver_await never 3; then echo answered; else echo \"gave up\"; fi\ndriver_kill",
            environment: environment)
        let pid = try #require(repository.lines(of: repository.driverState.appending(path: "launches.log")).first)

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardOutput == "gave up\n")
        #expect(try repository.driverTicks() == 30)
        #expect(try repository.driverSignals() == ["TERM \(pid)"])
        #expect(try repository.lines(of: repository.sleepLog) == ["1"])
        #expect(try repository.liveDrivers().isEmpty)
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

/// Reading what the runner left behind, and running its platform driver library on its own.
extension RunnerStandIns {
    /// Runs `body` in a bash that sources the throwaway repository's scripts/lib/platform-driver.sh and the scripted
    /// driver, with a fresh run folder and its channel in `DRIVER_CHANNEL`, and `fail` and `runner_sleep` as the runner
    /// defines them.
    func runDriverLibrary(_ body: String, environment: [String: String]) async throws -> ProcessResult {
        let scripts = runner.deletingLastPathComponent().path(percentEncoded: false)
        let harness = scratch.appending(path: "driver-library.sh")
        try """
            set -uo pipefail
            fail() { echo "test.sh: $*" >&2; exit 1; }
            runner_sleep() { "${FABRIC_SLEEP:-/bin/sleep}" "$1"; }
            SCRIPT_DIR='\(scripts)'
            REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
            RUN_ROOT="$REPO_ROOT/.tools/run"
            FABRIC_RUN_DIR="$RUN_ROOT/library"
            source "$SCRIPT_DIR/lib/platform-driver.sh"
            source "$FABRIC_DRIVER_TEST_OVERRIDES"
            DRIVER_CHANNEL="$FABRIC_RUN_DIR/driver"
            mkdir -p "$DRIVER_CHANNEL" && : > "$DRIVER_CHANNEL/requests.jsonl" && : > "$DRIVER_CHANNEL/responses.jsonl"
            \(body)

            """.write(to: harness, atomically: true, encoding: .utf8)
        return try await Tooling.run(URL(filePath: "/bin/bash"), arguments: [harness.path(percentEncoded: false)], environment: environment)
    }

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

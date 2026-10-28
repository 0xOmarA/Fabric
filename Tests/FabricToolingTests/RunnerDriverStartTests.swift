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

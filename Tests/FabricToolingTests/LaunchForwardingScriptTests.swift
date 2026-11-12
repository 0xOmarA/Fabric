import FabricTestScratchTesting
import Foundation
import Testing

/// The scripts that start Fabric code through LaunchServices pass on the run's settings Fabric's `LaunchForwarding`
/// passes on (`FABRIC_SIGNPOSTS`, `FABRIC_WINDOW_SCREEN`), which LaunchServices would drop: the platform suite's
/// `driver_launch` (scripts/lib/platform-driver.sh) and the XCUI runner's variables (scripts/gui-automation.sh). Each
/// runs against stand-ins on `PATH` (`open`, `xcode-select`, `xcodebuild`), so nothing is opened or built.
@Suite(.scratchDirectory)
struct LaunchForwardingScriptTests {
    /// The settings of a quiet run on the built-in display.
    private static let quietRun = ["FABRIC_SIGNPOSTS": "off", "FABRIC_WINDOW_SCREEN": "builtin"]

    /// This test process's environment without either setting, so a test of an unset run does not inherit the
    /// machine queue's.
    private static var bareBase: [String: String] {
        ProcessInfo.processInfo.environment.filter { !quietRun.keys.contains($0.key) }
    }

    /// `driver_launch` opens the driver with both settings as `open --env`, in name order, so the driver, which hands
    /// them to every app it opens, and those apps make no signposts in a quiet run.
    @Test func driverLaunchPassesTheSignpostSwitchAndWindowScreenToOpen() async throws {
        // Arrange
        let stand = try OpenStandIn()

        // Act
        let result = try await stand.launchDriver(environment: Self.quietRun)

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(
            try stand.arguments() == [
                "-g", "-n", "--env", "FABRIC_SIGNPOSTS=off", "--env", "FABRIC_WINDOW_SCREEN=builtin", "/stand-in/Driver.app",
                "--args", "--channel", "/stand-in/channel",
            ])
    }

    /// Without either setting `driver_launch` passes no `--env`.
    @Test func driverLaunchPassesNoSettingTheRunDoesNotHave() async throws {
        // Arrange
        let stand = try OpenStandIn()

        // Act
        let result = try await stand.launchDriver(environment: [:], inheriting: Self.bareBase)

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(try stand.arguments() == ["-g", "-n", "/stand-in/Driver.app", "--args", "--channel", "/stand-in/channel"])
    }

    /// The XCUI runner is given a quiet run's switch as a `TEST_RUNNER_` variable, which the test passes on to the app
    /// it launches. Only a run that does not ask for the built-in display gets this far: one that does is refused before
    /// xcodebuild (`UITestScriptScreenTests`).
    @Test func guiAutomationPassesTheSignpostSwitchToTheRunner() async throws {
        // Arrange
        let path = try Self.xcodeStandIns()

        // Act
        let result = try await Self.dryRun(environment: ["FABRIC_SIGNPOSTS": "off", "PATH": path], inheriting: Self.bareBase)
        let call = try #require(result.standardOutput.split(separator: "\n").first { $0.contains(" test ") })

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(call.contains(" TEST_RUNNER_FABRIC_SIGNPOSTS=off "))
        #expect(!call.contains("TEST_RUNNER_FABRIC_WINDOW_SCREEN"))
    }

    /// Without either setting the XCUI runner is given neither.
    @Test func guiAutomationPassesNoSettingTheRunDoesNotHave() async throws {
        // Arrange
        let path = try Self.xcodeStandIns()

        // Act
        let result = try await Self.dryRun(environment: ["PATH": path], inheriting: Self.bareBase)
        let call = try #require(result.standardOutput.split(separator: "\n").first { $0.contains(" test ") })

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(!call.contains("TEST_RUNNER_FABRIC_SIGNPOSTS"))
        #expect(!call.contains("TEST_RUNNER_FABRIC_WINDOW_SCREEN"))
    }

    /// Runs `scripts/gui-automation.sh --dry-run` on a stand-in bundle path: it prints its calls and changes nothing.
    private static func dryRun(environment: [String: String], inheriting base: [String: String]) async throws -> ProcessResult {
        try await Tooling.run(
            Tooling.script("gui-automation.sh"), arguments: ["--app", "/stand-in/Fabric.app", "--dry-run"], environment: environment,
            inheriting: base)
    }

    /// A `PATH` whose `xcode-select` names an Xcode developer folder and whose `xcodebuild` exists, in front of the
    /// test process's own.
    private static func xcodeStandIns() throws -> String {
        let bin = try Tooling.makeScratchDirectory().appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try writeExecutable("#!/bin/sh\necho /Applications/Xcode.app/Contents/Developer\n", to: bin.appending(path: "xcode-select"))
        try writeExecutable("#!/bin/sh\nexit 0\n", to: bin.appending(path: "xcodebuild"))
        return "\(bin.path(percentEncoded: false)):\(ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")"
    }

    /// Writes an executable script.
    fileprivate static func writeExecutable(_ text: String, to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
    }
}

/// A stand-in `/usr/bin/open` on `PATH` that records each argument on a line of its own, and a shell that sources the
/// real scripts/lib/platform-driver.sh and calls its `driver_launch`.
private struct OpenStandIn {
    /// The folder holding the stand-in.
    let bin: URL
    /// The stand-in's record.
    let log: URL

    /// Writes the stand-in.
    init() throws {
        let scratch = try Tooling.makeScratchDirectory()
        bin = scratch.appending(path: "bin", directoryHint: .isDirectory)
        log = scratch.appending(path: "open.log")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try LaunchForwardingScriptTests.writeExecutable(
            "#!/bin/sh\nfor argument in \"$@\"; do printf '%s\\n' \"$argument\" >> \"$OPEN_LOG\"; done\n", to: bin.appending(path: "open"))
    }

    /// Calls `driver_launch /stand-in/Driver.app /stand-in/channel` with `environment` over `base`.
    func launchDriver(environment: [String: String], inheriting base: [String: String] = ProcessInfo.processInfo.environment)
        async throws -> ProcessResult
    {
        let library = Tooling.script("lib/platform-driver.sh").path(percentEncoded: false)
        let path = "\(bin.path(percentEncoded: false)):\(base["PATH"] ?? "/usr/bin:/bin")"
        return try await Tooling.run(
            URL(filePath: "/bin/bash"), arguments: ["-c", "source \"$1\" && driver_launch /stand-in/Driver.app /stand-in/channel", "bash", library],
            environment: environment.merging(["PATH": path, "OPEN_LOG": log.path(percentEncoded: false)]) { _, new in new },
            inheriting: base)
    }

    /// The arguments the stand-in was given, in order; none when it never ran.
    func arguments() throws -> [String] {
        guard FileManager.default.fileExists(atPath: log.path(percentEncoded: false)) else {
            return []
        }
        return try String(contentsOf: log, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
    }
}

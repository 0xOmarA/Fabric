import FabricTestScratchTesting
import Foundation
import Testing

/// `driver_launch` of `scripts/lib/platform-driver.sh` starts the platform suite's interface driver through LaunchServices
/// (`open`), which passes none of the caller's environment on, so it hands the run's `FABRIC_WINDOW_SCREEN` to `open` as
/// `--env` (the driver passes it on to the scratch bundles it opens, whose windows then open on the built-in display).
/// The function runs sourced from the library, with a stand-in `open` first on `PATH` that writes its arguments to a
/// file and starts nothing.
@Suite(.scratchDirectory)
struct DriverLaunchScreenTests {
    /// A run with `FABRIC_WINDOW_SCREEN=builtin` opens the driver in the background, as a new instance, with the
    /// variable, then the bundle and its channel.
    @Test func driverLaunchPassesTheRunsWindowScreenRequestToOpen() async throws {
        // Arrange
        let stand = try Self.standInOpen()

        // Act
        let result = try await Self.launch(stand, screen: "builtin")
        let arguments = try Self.arguments(stand)

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(arguments == ["-g", "-n", "--env", "FABRIC_WINDOW_SCREEN=builtin", "/Apps/Driver.app", "--args", "--channel", "/runs/driver"])
    }

    /// A run without the variable passes no `--env`.
    @Test func driverLaunchWithoutTheRequestPassesNoEnvironment() async throws {
        // Arrange
        let stand = try Self.standInOpen()

        // Act
        let result = try await Self.launch(stand, screen: nil)
        let arguments = try Self.arguments(stand)

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(arguments == ["-g", "-n", "/Apps/Driver.app", "--args", "--channel", "/runs/driver"])
    }

    /// A folder holding a stand-in `open` that writes each argument on a line of `open.args` beside it.
    private static func standInOpen() throws -> URL {
        let folder = try Tooling.makeScratchDirectory()
        let open = folder.appending(path: "open")
        try "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$(dirname \"$0\")/open.args\"\n".write(to: open, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: open.path(percentEncoded: false))
        return folder
    }

    /// Sources the library and runs `driver_launch` on a bundle and a channel, with `folder` first on `PATH` and the
    /// run's `FABRIC_WINDOW_SCREEN` set to `screen` (unset when nil, whatever this process's environment says) and no
    /// `FABRIC_SIGNPOSTS` (the machine queue sets it; `LaunchForwardingScriptTests` covers it).
    private static func launch(_ folder: URL, screen: String?) async throws -> ProcessResult {
        let library = Tooling.script("lib/platform-driver.sh").path(percentEncoded: false)
        var base = ProcessInfo.processInfo.environment
        base["FABRIC_WINDOW_SCREEN"] = nil
        base["FABRIC_SIGNPOSTS"] = nil
        var environment = ["PATH": folder.path(percentEncoded: false) + ":/usr/bin:/bin"]
        if let screen {
            environment["FABRIC_WINDOW_SCREEN"] = screen
        }
        return try await Tooling.run(
            URL(filePath: "/bin/bash"), arguments: ["-c", "source \"$1\" && driver_launch \"$2\" \"$3\"", "bash", library, "/Apps/Driver.app", "/runs/driver"],
            environment: environment, inheriting: base)
    }

    /// The arguments the stand-in `open` in `folder` received.
    private static func arguments(_ folder: URL) throws -> [String] {
        try String(contentsOf: folder.appending(path: "open.args"), encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
            .dropLast().map(String.init)
    }
}

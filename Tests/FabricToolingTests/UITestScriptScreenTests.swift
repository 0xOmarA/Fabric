import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/gui-automation.sh` hands the run's `FABRIC_WINDOW_SCREEN` to the UI-test runner in both modes
/// (`TEST_RUNNER_FABRIC_WINDOW_SCREEN`, which reaches the test process as `FABRIC_WINDOW_SCREEN`), so the app each test
/// launches opens its windows on the display the run asks for. Each run is a `--dry-run` over an assembled-looking
/// bundle with stand-in `xcode-select` and `xcodebuild` first on `PATH`: it prints the `xcodebuild` call and starts,
/// builds and writes nothing.
@Suite(.scratchDirectory)
struct UITestScriptScreenTests {
    /// gui-notify passes the request on beside the banner and the bundle identifier.
    @Test func guiNotifyPassesTheRunsWindowScreenRequestToTheRunner() async throws {
        // Arrange
        let stage = try Self.stage()

        // Act
        let result = try await Self.dryRun(["gui-notify", "--banner", "Hello", "--app", stage.app], in: stage, screen: "builtin")

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardOutput.contains(" TEST_RUNNER_FABRIC_WINDOW_SCREEN=builtin "))
        #expect(result.standardOutput.contains(" TEST_RUNNER_FABRIC_XCUI_BUNDLE_ID=app.fabric.mac.screen-test "))
    }

    /// gui-automation passes it on too.
    @Test func guiAutomationPassesTheRunsWindowScreenRequestToTheRunner() async throws {
        // Arrange
        let stage = try Self.stage()

        // Act
        let result = try await Self.dryRun(["gui-automation", "--app", stage.app], in: stage, screen: "builtin")

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        #expect(result.standardOutput.contains(" TEST_RUNNER_FABRIC_WINDOW_SCREEN=builtin "))
    }

    /// Without the variable neither mode names it.
    @Test func neitherModePassesARequestTheRunDidNotMake() async throws {
        // Arrange
        let stage = try Self.stage()

        // Act
        let notify = try await Self.dryRun(["gui-notify", "--banner", "Hello", "--app", stage.app], in: stage, screen: nil)
        let automation = try await Self.dryRun(["gui-automation", "--app", stage.app], in: stage, screen: nil)

        // Assert
        #expect(notify.status == 0 && automation.status == 0)
        #expect(!notify.standardOutput.contains("FABRIC_WINDOW_SCREEN"))
        #expect(!automation.standardOutput.contains("FABRIC_WINDOW_SCREEN"))
    }

    /// A scratch folder with stand-in tools and a bundle that has an Info.plist naming its identifier.
    private struct Stage {
        /// The stand-in tools.
        let tools: URL
        /// The bundle's path.
        let app: String
    }

    /// Makes the stand-in `xcode-select` (which names a developer directory inside Xcode.app), `xcodebuild` (which must
    /// never run in a dry run, so it fails) and the bundle.
    private static func stage() throws -> Stage {
        let scratch = try Tooling.makeScratchDirectory()
        let tools = scratch.appending(path: "tools", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        let scripts = [
            "xcode-select": "#!/bin/sh\necho /Applications/Xcode.app/Contents/Developer\n",
            "xcodebuild": "#!/bin/sh\necho 'xcodebuild ran in a dry run' >&2\nexit 1\n",
        ]
        for (name, text) in scripts {
            let url = tools.appending(path: name)
            try text.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
        }
        let app = scratch.appending(path: "Fabric.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: app.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "app.fabric.mac.screen-test"], format: .xml, options: 0)
        try plist.write(to: app.appending(path: "Contents/Info.plist"))
        return Stage(tools: tools, app: app.path(percentEncoded: false))
    }

    /// Runs the script with `arguments` and `--dry-run`, the stand-ins first on `PATH`, and the run's
    /// `FABRIC_WINDOW_SCREEN` set to `screen` (unset when nil, whatever this process's environment says).
    private static func dryRun(_ arguments: [String], in stage: Stage, screen: String?) async throws -> ProcessResult {
        var base = ProcessInfo.processInfo.environment
        base["FABRIC_WINDOW_SCREEN"] = nil
        var environment = ["PATH": stage.tools.path(percentEncoded: false) + ":/usr/bin:/bin"]
        if let screen {
            environment["FABRIC_WINDOW_SCREEN"] = screen
        }
        return try await Tooling.run(Tooling.script("gui-automation.sh"), arguments: arguments + ["--dry-run"], environment: environment, inheriting: base)
    }
}
